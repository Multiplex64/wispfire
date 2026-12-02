@tool
extends EditorPlugin

var toolbar_button: Button
var active_task_id: int = -1
var is_busy: bool = false
var can_pull: bool = false

# Lightweight container to hold command results and emit an awaitable signal
class GitTask extends RefCounted:
	signal completed(result: GitTask)
	var exit_code: int = -1
	var output: String = ""

	var ok: bool:
		get: return exit_code == 0

	func _finish(code: int, text: String) -> void:
		exit_code = code
		output = text
		completed.emit(self)

func _update_button() -> void:
	if can_pull:
		toolbar_button.text = "Sync Updates"
	else:
		toolbar_button.text = "Check for Updates"

func _enter_tree() -> void:
	toolbar_button = Button.new()
	_update_button()
	toolbar_button.pressed.connect(_on_button_pressed)
	add_control_to_container(CONTAINER_TOOLBAR, toolbar_button)


func _exit_tree() -> void:
	if active_task_id != -1 and not WorkerThreadPool.is_task_completed(active_task_id):
		WorkerThreadPool.wait_for_task_completion(active_task_id)

	if is_instance_valid(toolbar_button):
		remove_control_from_container(CONTAINER_TOOLBAR, toolbar_button)
		toolbar_button.queue_free()


func _on_button_pressed() -> void:
	if is_busy:
		return

	is_busy = true
	toolbar_button.disabled = true
	if can_pull:
		toolbar_button.text = "Pulling..."

		# 1. Run git pull and pause here until the worker thread finishes
		var pull := await _run_git(["fetch"])

		# Guard in case the plugin was disabled while the command was running
		if not is_instance_valid(self) or not is_instance_valid(toolbar_button):
			return

		# 2. Branch linearly based on the outcome
		if not pull.ok:
			if "CONFLICT" in pull.output:
				push_error("[Git] Merge conflict detected! Resolve conflicts before continuing:\n" + pull.output)
			elif "local changes" in pull.output:
				push_warning("[Git] Pull aborted due to uncommitted local changes.")
			else:
				push_error("[Git] Pull failed (code %d):\n%s" % [pull.exit_code, pull.output])

		elif "Already up to date." in pull.output:
			print("[Git] Already up to date.")

		else:
			# 3. Chain another threaded Git command seamlessly if new changes arrived
			var log_res := await _run_git(["log", "-1", "--oneline"])
			print("[Git] Updated to: ", log_res.output)
			EditorInterface.get_resource_filesystem().scan()
	else:
		toolbar_button.text = "Fetching..."

		# 1. Run git fetch and pause here until the worker thread finishes
		var fetch := await _run_git(["fetch"])
		
		# Guard in case the plugin was disabled while the command was running
		if not is_instance_valid(self) or not is_instance_valid(toolbar_button):
			return
			
		# 2. Branch linearly based on fetch outcomes
		if not fetch.ok:
			if "Could not resolve host" in fetch.output or "unable to access" in fetch.output:
				push_warning("[Git] Fetch failed: Could not reach remote (check internet connection).")
			elif "Authentication failed" in fetch.output or "Permission denied" in fetch.output:
				push_error("[Git] Fetch failed: Authentication error:\n" + fetch.output)
			else:
				push_error("[Git] Fetch failed (code %d):\n%s" % [fetch.exit_code, fetch.output])

		elif fetch.output.is_empty():
			print("[Git] Remote is up to date (nothing new fetched).")

		else:
			can_pull = true
			print("[Git] Fetched remote updates:\n", fetch.output)

			# 3. Optional: check how many commits ahead/behind your current branch is
			var rev := await _run_git(["rev-list", "--left-right", "--count", "HEAD...@{u}"])
			if rev.ok:
				var counts := rev.output.split("\t")
				if counts.size() == 2:
					var ahead := int(counts[0])
					var behind := int(counts[1])
					print("[Git] Current branch is %d commit(s) behind, %d ahead." % [behind, ahead])
	# 4. Reset UI state in one place
	toolbar_button.disabled = false
	_update_button()
	is_busy = false


# Awaitable wrapper around WorkerThreadPool
func _run_git(subcommand_args: PackedStringArray) -> GitTask:
	var project_dir := ProjectSettings.globalize_path("res://")
	var full_args := PackedStringArray(["-C", project_dir])
	full_args.append_array(subcommand_args)

	var task := GitTask.new()
	active_task_id = WorkerThreadPool.add_task(_worker_execute.bind(task, full_args))
	return await task.completed


# Runs on the background worker thread
func _worker_execute(task: GitTask, args: PackedStringArray) -> void:
	var raw_output: Array = []
	var code := OS.execute("git", args, raw_output, true)
	var combined := "\n".join(raw_output).strip_edges()

	# Jump back to the main thread before emitting the signal
	task._finish.call_deferred(code, combined)
