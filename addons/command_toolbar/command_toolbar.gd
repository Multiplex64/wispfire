@tool
extends EditorPlugin

const CHECK_INTERVAL_SECONDS := 60.0

var _timer: Timer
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


func _enter_tree() -> void:
	toolbar_button = Button.new()
	_update_button()
	toolbar_button.pressed.connect(_on_button_pressed)
	add_control_to_container(CONTAINER_TOOLBAR, toolbar_button)
	
	_timer = Timer.new()
	_timer.wait_time = CHECK_INTERVAL_SECONDS
	_timer.one_shot = false  # Repeat continuously
	_timer.autostart = true  # Starts automatically once added to the tree
	_timer.timeout.connect(_git_fetch)
	add_child(_timer)


func _exit_tree() -> void:
	if active_task_id != -1 and not WorkerThreadPool.is_task_completed(active_task_id):
		WorkerThreadPool.wait_for_task_completion(active_task_id)

	if is_instance_valid(toolbar_button):
		remove_control_from_container(CONTAINER_TOOLBAR, toolbar_button)
		toolbar_button.queue_free()
		
	if is_instance_valid(_timer):
		_timer.stop()
		_timer.queue_free()
		_timer = null


func _update_button() -> void:
	if can_pull:
		toolbar_button.text = "Sync Updates"
		toolbar_button.modulate = Color.RED
	else:
		toolbar_button.text = "Check for Updates"
		toolbar_button.modulate = Color.WHITE


func _git_fetch(silence:bool = true) -> void:
	if is_busy:
		return

	is_busy = true
	if not silence:
		toolbar_button.text = "Checking for Updates..."
		toolbar_button.disabled = true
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
		if not silence:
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
	
	_update_button()
	_timer.start()
	toolbar_button.disabled = false	
	is_busy = false
	
	
func _git_pull() -> void:
	if is_busy:
		return

	is_busy = true
	toolbar_button.disabled = true
	toolbar_button.text = "Syncing Code..."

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
		can_pull = false
	
	_update_button()
	_timer.start()
	toolbar_button.disabled = false
	is_busy = false


func _on_button_pressed() -> void:
	if can_pull:
		await _git_pull()
	else:
		await _git_fetch(false)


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
