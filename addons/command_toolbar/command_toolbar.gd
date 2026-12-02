@tool
extends EditorPlugin

var toolbar_button: Button
var active_task_id: int = -1


func _enter_tree() -> void:
	toolbar_button = Button.new()
	toolbar_button.text = "Git Status"
	toolbar_button.tooltip_text = "Run git status in background thread"
	toolbar_button.pressed.connect(_on_button_pressed)

	add_control_to_container(CONTAINER_TOOLBAR, toolbar_button)


func _exit_tree() -> void:
	# Wait for any running task to finish before tearing down the plugin
	if active_task_id != -1 and not WorkerThreadPool.is_task_completed(active_task_id):
		WorkerThreadPool.wait_for_task_completion(active_task_id)

	if is_instance_valid(toolbar_button):
		remove_control_from_container(CONTAINER_TOOLBAR, toolbar_button)
		toolbar_button.queue_free()


func _on_button_pressed() -> void:
	# Prevent overlapping Git commands and index.lock conflicts
	if active_task_id != -1 and not WorkerThreadPool.is_task_completed(active_task_id):
		return

	toolbar_button.disabled = true
	toolbar_button.text = "Running Git..."

	var project_dir := ProjectSettings.globalize_path("res://")
	var git_args := PackedStringArray(["-C", project_dir, "status", "--short"])

	# Bind arguments to the Callable and queue it on the worker pool
	active_task_id = WorkerThreadPool.add_task(
		_run_git_command.bind(git_args),
		false,
		"Editor Git Command"
	)


func _run_git_command(args: PackedStringArray) -> void:
	var output: Array = []
	var exit_code := OS.execute("git", args, output, true)

	# Return to the main thread before modifying UI nodes or editor state
	call_deferred("_on_git_command_finished", exit_code, output)


func _on_git_command_finished(exit_code: int, output: Array) -> void:
	toolbar_button.disabled = false
	toolbar_button.text = "Git Status"

	var combined_output := "\n".join(output).strip_edges()
	if exit_code == 0:
		print("[Git Runner] Success:\n", combined_output if not combined_output.is_empty() else "Working tree clean.")
	else:
		push_warning("[Git Runner] Command failed (exit code %d):\n%s" % [exit_code, combined_output])

	# Optional: rescan filesystem if your Git command modified tracked files (e.g., git pull)
	EditorInterface.get_resource_filesystem().scan()
