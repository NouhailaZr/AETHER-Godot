extends Node

var failures: Array[String] = []

func check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
		push_error(message)

func _ready() -> void:
	var loader = load("res://scripts/fits_image_loader.gd")
	var valid: Dictionary = loader.load_image("res://tests/fixtures/release/valid_i16.fits")
	check(valid.get("ok", false), "Valid 16-bit FITS loads")
	if valid.get("ok", false):
		check(valid.get("width", 0) == 4 and valid.get("height", 0) == 3, "FITS dimensions are preserved")
		check(valid.get("bitpix", 0) == 16, "FITS BITPIX is detected")
		check(absf(float(valid.get("pixel_scale_arcsec", 0.0)) - 0.04) < 0.0001, "FITS angular scale is detected")
		var image: Image = valid["image"]
		check(image.get_width() == 4 and image.get_height() == 3, "Decoded FITS image has expected dimensions")
		check(image.get_pixel(0, 0).r > image.get_pixel(0, 2).r, "FITS rows use astronomical vertical orientation")
	var extension: Dictionary = loader.load_image("res://tests/fixtures/release/image_extension.fits")
	check(extension.get("ok", false), "FITS IMAGE extension loads after an empty primary HDU")
	var truncated: Dictionary = loader.load_image("res://tests/fixtures/release/truncated.fits")
	check(not truncated.get("ok", true), "Truncated FITS is rejected")
	var compressed: Dictionary = loader.load_image("res://tests/fixtures/release/compressed_header.fits")
	check(not compressed.get("ok", true), "Compressed FITS is rejected with a controlled error")
	print("RELEASE DATA CHECK: ", failures.size(), " failures")
	get_tree().quit(0 if failures.is_empty() else 1)
