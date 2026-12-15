extends Node2D

func _ready() -> void:
	print("t48 game print")
	push_warning("t48 game warning")


func _process(delta: float) -> void:
	rotation += delta
