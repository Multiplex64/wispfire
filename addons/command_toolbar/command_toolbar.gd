@tool
extends EditorPlugin

const CHECK_INTERVAL_SECONDS: float = 300.0 # Check every 5 minutes

var pull_button: Button
var check_timer: Timer
var fetch_thread: Thread
var is_checking: bool = false

func _enter_tree() -> void:
	# 1. Create the toolbar button
	pull_button = Button.new()
	pull_button.text = "Git Pull"
	pull_button.tooltip_text = "Pull latest changes from the repository"
	pull_button.pressed.connect(_on_pull_pressed)
	add_control_to_container(EditorPlugin.CONTAINER_TOOLBAR, pull_button)
	
	# 2. Set up the periodic timer
	check_timer = Timer.new()
	check_timer.wait_time = CHECK_INTERVAL_SECONDS
	check_timer.autostart = true
	check_timer.timeout.connect(_start_background_check)
	add_child(check_timer)
	
	# Run an initial check shortly after the editor opens
	_start_background_check()

func _exit_tree() -> void:
	if check_timer:
		check_timer.stop()
		check_timer.queue_free()
		
	# Wait for any active background thread to finish before closing
	if fetch_thread and fetch_thread.is_started():
		fetch_thread.wait_to_finish()
		
	if pull_button:
		remove_control_from_container(EditorPlugin.CONTAINER_TOOLBAR, pull_button)
		pull_button.queue_free()

func _start_background_check() -> void:
	# Prevent overlapping checks if the network is slow
	if is_checking:
		return
		
	is_checking = true
	if fetch_thread and fetch_thread.is_started():
		fetch_thread.wait_to_finish()
		
	fetch_thread = Thread.new()
	fetch_thread.start(_check_remote_changes)

func _check_remote_changes() -> void:
	var project_path: String = ProjectSettings.globalize_path("res://")
	var fetch_output: Array = []
	
	# 1. Fetch latest remote metadata silently
	var fetch_code: int = OS.execute("git", ["-C", project_path, "fetch"], fetch_output, true)
	
	var updates_available: bool = false
	if fetch_code == 0:
		# 2. Compare local HEAD against the upstream tracking branch (@{u})
		var rev_output: Array = []
		var rev_code: int = OS.execute("git", ["-C", project_path, "rev-list", "HEAD..@{u}", "--count"], rev_output, true)
		
		if rev_code == 0 and rev_output.size() > 0:
			var behind_count: int = int(rev_output[0].strip_edges())
			updates_available = behind_count > 0
			
	# Safely hand the result back to the main UI thread
	call_deferred("_on_check_completed", updates_available)

func _on_check_completed(updates_available: bool) -> void:
	is_checking = false
	if not is_instance_valid(pull_button):
		return
		
	if updates_available:
		pull_button.text = "Git Pull (Updates!)"
		pull_button.modulate = Color(0.4, 1.0, 0.4) # Highlight green
	else:
		pull_button.text = "Git Pull"
		pull_button.modulate = Color(1.0, 1.0, 1.0) # Reset to default

func _on_pull_pressed() -> void:
	print("Running git pull...")
	var output: Array = []
	var project_path: String = ProjectSettings.globalize_path("res://")
	
	var exit_code: int = OS.execute("git", ["-C", project_path, "pull"], output, true)
	
	if exit_code == 0:
		print("Git pull succeeded:\n", "\n".join(output))
		# Reset button state after pulling
		pull_button.text = "Git Pull"
		pull_button.modulate = Color(1.0, 1.0, 1.0)
		EditorInterface.get_resource_filesystem().scan()
	else:
		push_error("Git pull failed (Exit Code %d):\n%s" % [exit_code, "\n".join(output)])