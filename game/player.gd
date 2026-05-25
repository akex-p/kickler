extends CharacterBody3D

@export_group("Movement")
## Base horizontal movement speed
@export var move_speed: float = 7.0
## How fast the player accelerates on the ground
@export var ground_acceleration: float = 12.0
## How fast the player accelerates in the air
@export var air_acceleration: float = 3.0
## Friction when standing still or walking normally
@export var ground_friction: float = 14.0
 
@export_group("Slide")
## Friction while sliding forward (kick held, moving with momentum)
@export var slide_friction: float = 0.2
## Extra friction applied when steering against slide direction — higher = sharper braking
@export var slide_countersteer_friction: float = 6.0
## How much of the speed lost to countersteering is banked as charge (0–1)
@export var slide_brake_charge_efficiency: float = 0.75
## Speed below which a slide transitions into a static crouch
@export var slide_to_crouch_threshold: float = 2.0

@export_group("Jump")
## Base jump velocity at zero horizontal speed
@export var jump_velocity_base: float = 5.5
## Bonus jump velocity per unit of horizontal speed — no cap, faster = higher
@export var jump_velocity_momentum_scale: float = 0.06
## How long (seconds) the player can hold jump to extend the arc
@export var jump_hold_time: float = 0.22
## Upward force per second while holding jump
@export var jump_hold_force: float = 22.0

@export_group("Kick / Dropkick")
## Base forward impulse added when kick is pressed mid-air
@export var kick_air_impulse: float = 7.0
## Current horizontal speed multiplies the air-kick impulse by this — no cap
@export var kick_air_momentum_scale: float = 0.35
## Max time (seconds) between two clicks to count as a double-click
@export var dropkick_double_click_window: float = 0.3
## Stored charge is multiplied by this for the final dropkick impulse
@export var dropkick_impulse_scale: float = 1.2
## Maximum storable charge (speed units)
@export var dropkick_charge_max: float = 30.0
## Charge decays slowly while not actively building so it can't be hoarded forever
@export var dropkick_charge_decay: float = 2.0

@export_group("Camera")
@export var mouse_sensitivity: float = 0.1
@export var invert_x: bool = false
@export var invert_y: bool = false
## How far the camera dips when sliding/crouching
@export var crouch_camera_offset: float = 0.55
## FOV at zero speed
@export var fov_base: float = 75.0
## FOV added at maximum expected speed — scales linearly with h_speed
@export var fov_speed_scale: float = 0.4
## How fast FOV lerps toward target
@export var fov_lerp_speed: float = 6.0
## Maximum extra FOV that can be added by speed alone
@export var fov_max_bonus: float = 20.0

@export_group("Landing Shake")
## Minimum charge stored to trigger any landing shake
@export var shake_charge_threshold: float = 2.0
## Maximum downward dip of the camera on landing (degrees)
@export var shake_dip_max: float = 6.0
## Duration of the downward punch (seconds)
@export var shake_punch_duration: float = 0.07
## Duration of the spring-back (seconds)
@export var shake_return_duration: float = 0.18

@export_group("Nodes")
@export var HEAD: Node3D
@export var CAMERA: Camera3D
@export var HEADBOB_ANIMATION: AnimationPlayer
@export var JUMP_ANIMATION: AnimationPlayer
@export var CROUCH_ANIMATION: AnimationPlayer
@export var kick_bar: ProgressBar
@export var dropkick_bar: ProgressBar

var gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")

# Jump
var _jump_held: bool = false
var _jump_hold_timer: float = 0.0
var _was_on_floor: bool = false

# Kick / slide
var _kick_held: bool = false
var _is_sliding: bool = false
var _is_crouching: bool = false
var _was_crouching: bool = false
var _air_kick_used: bool = false

# Dropkick / charge
var _dropkick_charge: float = 0.0
var _dropkick_used: bool = false
var _last_click_time: float = -999.0
var _charge_banked_this_land: float = 0.0

var _was_braking: bool = false

# Camera
var _mouse_input: Vector2 = Vector2.ZERO
var _camera_stand_y: float = 0.0
var _current_speed: float = 0.0
var _shake_offset_x: float = 0.0
var _shake_tween: Tween


func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	HEAD.rotation.y = rotation.y
	rotation.y = 0.0
	_camera_stand_y = HEAD.position.y
	HEADBOB_ANIMATION.play("RESET")
	JUMP_ANIMATION.play("RESET")
	CROUCH_ANIMATION.play("RESET")


#region Input/Process
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_mouse_input = event.relative

	if event is InputEventKey and event.keycode == KEY_ESCAPE and event.pressed:
		match Input.mouse_mode:
			Input.MOUSE_MODE_CAPTURED:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			Input.MOUSE_MODE_VISIBLE:
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		var now := Time.get_ticks_msec() / 1000.0
		if now - _last_click_time <= dropkick_double_click_window:
			_try_dropkick()
			_last_click_time = -999.0
		else:
			_last_click_time = now

func _physics_process(delta: float) -> void:
	var on_floor := is_on_floor()

	if not on_floor:
		velocity.y -= gravity * delta

	_rotate_camera()

	var input_dir := Input.get_vector("fps_left", "fps_right", "fps_forward", "fps_backward")
	var wish_dir := (
		Vector3(input_dir.x, 0.0, input_dir.y)
		.rotated(Vector3.UP, HEAD.rotation.y)
		.normalized()
	)

	_kick_held = Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)

	_update_slide_state(on_floor)
	_handle_jump(on_floor, delta)

	if Input.is_action_just_pressed("fps_kick") and not on_floor and not _air_kick_used:
		_apply_air_kick()

	_handle_horizontal(wish_dir, on_floor, delta)

	move_and_slide()

	_current_speed = Vector3.ZERO.distance_to(get_real_velocity())
	_update_fov(delta)
	_update_camera_crouch(delta)
	_play_headbob_animation(input_dir)
	_play_jump_animation()
	_play_crouch_animation()
	_update_charge_bar()

	if not _was_braking:
		_dropkick_charge = maxf(_dropkick_charge - dropkick_charge_decay * delta, 0.0)
	_was_braking = false

	_was_on_floor = on_floor
	_was_crouching = _is_crouching or _is_sliding
#endregion


#region Kick
func _handle_jump(on_floor: bool, delta: float) -> void:
	var jump_pressed := Input.is_action_just_pressed("fps_jump")
	var jump_held    := Input.is_action_pressed("fps_jump")

	if jump_pressed and on_floor:
		var h_speed := Vector2(velocity.x, velocity.z).length()
		velocity.y = jump_velocity_base + h_speed * jump_velocity_momentum_scale
		_jump_held = true
		_jump_hold_timer = 0.0
		JUMP_ANIMATION.play("jump", 0.25)

	if _jump_held:
		if jump_held and _jump_hold_timer < jump_hold_time and velocity.y > 0.0:
			velocity.y += jump_hold_force * delta
			_jump_hold_timer += delta
		else:
			_jump_held = false

	if Input.is_action_just_released("fps_jump") and velocity.y > 0.0:
		_jump_held = false
		velocity.y *= 0.45

func _apply_air_kick() -> void:
	_air_kick_used = true
	var h_speed := Vector2(velocity.x, velocity.z).length()
	var impulse  := kick_air_impulse + h_speed * kick_air_momentum_scale
	var forward  := -HEAD.global_transform.basis.z
	forward.y    = 0.0
	forward      = forward.normalized()
	velocity.x  += forward.x * impulse
	velocity.z  += forward.z * impulse
	if velocity.y < -2.0:
		velocity.y = -2.0

func _try_dropkick() -> void:
	if is_on_floor():
		return
	if _dropkick_charge <= 0.0:
		return
	if _dropkick_used:
		return
	_dropkick_used = true
	var impulse := _dropkick_charge * dropkick_impulse_scale
	var forward := -HEAD.global_transform.basis.z
	forward.y   = 0.0
	forward     = forward.normalized()
	velocity.x += forward.x * impulse
	velocity.z += forward.z * impulse
	if velocity.y < -2.0:
		velocity.y = -2.0
	_dropkick_charge = 0.0

func _update_slide_state(on_floor: bool) -> void:
	if on_floor and not _was_on_floor:
		_air_kick_used = false
		_dropkick_used = false
		# Trigger landing shake scaled to how much charge was banked before this jump
		_play_landing_shake(_charge_banked_this_land)
		_charge_banked_this_land = 0.0

	if on_floor:
		var h_speed := Vector2(velocity.x, velocity.z).length()
		if _kick_held:
			if h_speed > slide_to_crouch_threshold:
				_is_sliding   = true
				_is_crouching = false
			else:
				_is_sliding   = false
				_is_crouching = true
		else:
			_is_sliding   = false
			_is_crouching = false
	else:
		_is_sliding   = false
		_is_crouching = false
#endregion


#region Movement
func _handle_horizontal(wish_dir: Vector3, on_floor: bool, delta: float) -> void:
	if on_floor:
		if _is_sliding:
			_handle_slide(wish_dir, delta)
		elif _is_crouching:
			_handle_crouch_walk(wish_dir, delta)
		else:
			_handle_walk(wish_dir, delta)
	else:
		_handle_air(wish_dir, delta)

func _handle_slide(wish_dir: Vector3, delta: float) -> void:
	var vel_2d  := Vector2(velocity.x, velocity.z)
	var vel_dir := vel_2d.normalized()

	if wish_dir != Vector3.ZERO:
		var wish_2d := Vector2(wish_dir.x, wish_dir.z)
		var dot     := vel_dir.dot(wish_2d)
		if dot < 0.0:
			var h_before := vel_2d.length()
			var brake_t  = clamp((slide_countersteer_friction * -dot) * delta, 0.0, 1.0)
			velocity.x = lerp(velocity.x, 0.0, brake_t)
			velocity.z = lerp(velocity.z, 0.0, brake_t)
			var h_after := Vector2(velocity.x, velocity.z).length()
			var banked  := (h_before - h_after) * slide_brake_charge_efficiency
			_bank_charge(banked)
		else:
			velocity.x = lerp(velocity.x, 0.0, slide_friction * delta)
			velocity.z = lerp(velocity.z, 0.0, slide_friction * delta)
			velocity.x += wish_dir.x * 1.5 * delta
			velocity.z += wish_dir.z * 1.5 * delta
	else:
		velocity.x = lerp(velocity.x, 0.0, slide_friction * delta)
		velocity.z = lerp(velocity.z, 0.0, slide_friction * delta)

func _handle_crouch_walk(wish_dir: Vector3, delta: float) -> void:
	var target := wish_dir * (move_speed * 0.4)
	if wish_dir != Vector3.ZERO:
		velocity.x = lerp(velocity.x, target.x, ground_acceleration * delta)
		velocity.z = lerp(velocity.z, target.z, ground_acceleration * delta)
	else:
		velocity.x = lerp(velocity.x, 0.0, ground_friction * delta)
		velocity.z = lerp(velocity.z, 0.0, ground_friction * delta)

func _handle_walk(wish_dir: Vector3, delta: float) -> void:
	var h_speed := Vector2(velocity.x, velocity.z).length()

	if wish_dir != Vector3.ZERO:
		var vel_2d  := Vector2(velocity.x, velocity.z)
		var wish_2d := Vector2(wish_dir.x, wish_dir.z)
		if h_speed > move_speed and vel_2d.normalized().dot(wish_2d) < -0.3:
			var h_before := h_speed
			velocity.x = lerp(velocity.x, wish_dir.x * move_speed, ground_acceleration * delta)
			velocity.z = lerp(velocity.z, wish_dir.z * move_speed, ground_acceleration * delta)
			var h_after := Vector2(velocity.x, velocity.z).length()
			_bank_charge((h_before - h_after) * slide_brake_charge_efficiency)
		else:
			velocity.x = lerp(velocity.x, wish_dir.x * move_speed, ground_acceleration * delta)
			velocity.z = lerp(velocity.z, wish_dir.z * move_speed, ground_acceleration * delta)
	else:
		velocity.x = lerp(velocity.x, 0.0, ground_friction * delta)
		velocity.z = lerp(velocity.z, 0.0, ground_friction * delta)

func _handle_air(wish_dir: Vector3, delta: float) -> void:
	if wish_dir != Vector3.ZERO:
		var current_h := Vector2(velocity.x, velocity.z)
		var wish_2d   := Vector2(wish_dir.x, wish_dir.z) * move_speed
		var new_h     := current_h.lerp(wish_2d, air_acceleration * delta)
		if new_h.length() < current_h.length():
			new_h = new_h.normalized() * current_h.length()
		velocity.x = new_h.x
		velocity.z = new_h.y

func _bank_charge(amount: float) -> void:
	_dropkick_charge = minf(_dropkick_charge + amount, dropkick_charge_max)
	_charge_banked_this_land += amount
	_was_braking = true
#endregion


#region Animation
func _play_headbob_animation(input_dir: Vector2) -> void:
	if input_dir and is_on_floor() and not _is_sliding:
		var anim := "walk"
		var was_playing := HEADBOB_ANIMATION.current_animation == anim
		HEADBOB_ANIMATION.play(anim, 0.25)
		HEADBOB_ANIMATION.speed_scale = (_current_speed / move_speed) * 1.75
		if not was_playing:
			HEADBOB_ANIMATION.seek(float(randi() % 2))
	else:
		if HEADBOB_ANIMATION.current_animation == "walk":
			HEADBOB_ANIMATION.speed_scale = 1.0
			HEADBOB_ANIMATION.play("RESET", 1.0)

func _play_jump_animation() -> void:
	if not _was_on_floor and is_on_floor():
		var facing: Vector3 = CAMERA.get_global_transform().basis.x
		var facing_2d: Vector2 = Vector2(facing.x, facing.z).normalized()
		var vel_2d: Vector2 = Vector2(velocity.x, velocity.z).normalized()
		var side: float = round(vel_2d.dot(facing_2d))
		if side > 0:
			JUMP_ANIMATION.play("land_right", 0.25)
		elif side < 0:
			JUMP_ANIMATION.play("land_left", 0.25)
		else:
			JUMP_ANIMATION.play("land_center", 0.25)

func _play_crouch_animation() -> void:
	var crouched: bool = _is_crouching or _is_sliding
	if crouched and not _was_crouching:
		CROUCH_ANIMATION.play("crouch", 0.25)
	elif not crouched and _was_crouching:
		CROUCH_ANIMATION.play_backwards("crouch", 0.25)

func _play_landing_shake(charge: float) -> void:
	if charge < shake_charge_threshold: return
	
	var intensity = clamp(charge / dropkick_charge_max, 0.0, 1.0)
	var dip = shake_dip_max * intensity
	
	if _shake_tween: _shake_tween.kill()
	_shake_tween = create_tween()
	_shake_tween.tween_method(_set_shake_offset, 0.0, -dip, shake_punch_duration)
	_shake_tween.set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_QUAD)
	_shake_tween.tween_method(_set_shake_offset, -dip, 0.0, shake_return_duration)
	_shake_tween.set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_ELASTIC)

func _set_shake_offset(v: float) -> void:
	_shake_offset_x = v
#endregion


#region UI
func _update_charge_bar() -> void:
	dropkick_bar.max_value = dropkick_charge_max
	dropkick_bar.value     = _dropkick_charge
	if _air_kick_used:
		kick_bar.value = kick_bar.min_value
	else:
		kick_bar.value = kick_bar.max_value
#endregion


#region Camera
func _rotate_camera() -> void:
	var dx := _mouse_input.x * mouse_sensitivity * (-1.0 if invert_x else 1.0)
	var dy := _mouse_input.y * mouse_sensitivity * (-1.0 if invert_y else 1.0)
	HEAD.rotation_degrees.y -= dx
	HEAD.rotation_degrees.x -= dy
	HEAD.rotation.x = clamp(HEAD.rotation.x, deg_to_rad(-89.0), deg_to_rad(89.0))
	_mouse_input = Vector2.ZERO

func _update_fov(delta: float) -> void:
	var h_speed    := Vector2(velocity.x, velocity.z).length()
	var bonus      = clamp(h_speed * fov_speed_scale, 0.0, fov_max_bonus)
	var target_fov = fov_base + bonus
	CAMERA.fov = lerp(CAMERA.fov, target_fov, fov_lerp_speed * delta)

func _update_camera_crouch(delta: float) -> void:
	var crouched := _is_sliding or _is_crouching
	var target_y := _camera_stand_y - crouch_camera_offset if crouched else _camera_stand_y
	HEAD.position.y = lerp(HEAD.position.y, target_y, 12.0 * delta)
	CAMERA.position.y = _shake_offset_x
#endregion
