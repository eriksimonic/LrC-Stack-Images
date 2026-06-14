LR Image Stacker Export v1.0

This Lightroom Classic export plugin renders selected photos as temporary
16-bit TIFF files, optionally aligns them with Hugin align_image_stack, stacks
them with FFmpeg arithmetic averaging or Hugin enfuse, imports the final stacked TIFF into the current catalog,
and removes temporary data after a successful run. The final stack is written
beside Lightroom's rendered stack_temp folder.

Recommended external tools:
- align_image_stack from Hugin, used for optional alignment
- ffmpeg, used for true arithmetic average stacking
- enfuse from Hugin, used for optional exposure/focus fusion experiments

The export dialog has a Hugin bin folder setting. Leave the individual tool
override fields blank to let the plugin use, in order:
- the configured Hugin bin folder
- common Hugin install folders, such as C:\Program Files\Hugin\bin
- align_image_stack and enfuse from PATH

If Hugin is not installed, the plugin shows this install command:

winget install --id Hugin.Hugin -e

Recommended Lightroom export setup:
- File settings can be left to plugin defaults; the plugin forces TIFF, 16-bit,
  no compression
- Use this export service with two or more selected photos from the same folder
- In Lightroom's Export Location section, choose the same folder as the original
  photo and enable the stack_temp_YYYYMMDD_HHMMSS subfolder.

Image Stacker settings:
- Hugin bin folder: Folder containing Hugin command-line tools. Usually
  C:\Program Files\Hugin\bin. If blank, the plugin tries common Hugin folders
  and then PATH.
- Alignment tool override: Optional full path to align_image_stack.exe. Leave
  blank unless the automatic Hugin bin detection picks the wrong tool.
- Stacking tool override: Optional full path to enfuse.exe. Leave blank unless
  the automatic Hugin bin detection picks the wrong tool.
- FFmpeg tool: Optional full path to ffmpeg.exe. Leave as ffmpeg if ffmpeg is in
  PATH.
- Run alignment before stacking: Runs align_image_stack before stacking. Turn this
  off only when the images are already aligned.
- Use true average stack: Recommended for astro/luminosity stacks. Uses FFmpeg
  to average the frames mathematically, preserving brightness and saturation
  better than enfuse exposure fusion.
- Exposure weight: Enfuse well-exposedness weight. Use 0 for neutral luminosity
  stacking when true average stack is off. Higher values act like exposure
  fusion and can create halos around bright objects on dark backgrounds.
- Saturation weight: Enfuse color-saturation weight. Use 0 for neutral stacks.
  Higher values favor more saturated pixels.
- Contrast weight: Enfuse local-contrast weight. Use 0 for neutral stacks.
  Higher values behave more like focus or contrast fusion.
- Entropy weight: Enfuse local-detail entropy weight. Use 0 for neutral stacks.
  Higher values can change faint detail and background structure.
- Use enfuse hard mask: Uses abrupt winner-take-more masks instead of smooth
  blending. Usually off for luminosity/astro-style stacks; sometimes useful for
  focus stacks.
- Extra enfuse args: Advanced raw command-line options appended to enfuse. Leave
  blank unless testing a specific enfuse option.
- Overwrite existing stacked TIFF: Deletes an existing output file with the same
  name before stacking.
- Delete temporary files after success: Removes stack_temp data after a fully
  successful run. Turn off when troubleshooting logs or intermediate TIFFs.

Suggested enfuse presets:
- Same brightness/saturation as source frames: Use true average stack on.
- Enfuse neutral attempt: Use true average stack off, Exposure 0, Saturation 0,
  Contrast 0, Entropy 0, hard mask off, extra args blank. Enfuse may still not
  match a true average on dark astro images.
- Exposure fusion: Exposure 1, Saturation 0, Contrast 0, Entropy 0, hard mask
  off. This can produce halos around bright targets.
- Focus-like stack: Contrast 1, other weights 0, hard mask on.

Output naming:
- Lightroom renders the selected photos into a temporary stack folder. The
  stacked image is named from the first rendered TIFF:
  first-image-name_stack_YYYYMMDD_HHMMSS.tif
- Temporary files are written to Lightroom's render folder or, if Lightroom
  honors same-folder export settings, a sibling folder inside the source folder:
  stack_temp_YYYYMMDD_HHMMSS

Files/folders written beside the stack_temp folder:
- first-image-name_stack_YYYYMMDD_HHMMSS.tif

Files written inside stack_temp_YYYYMMDD_HHMMSS:
- image_stacker_diagnostic.txt
- align_image_stack.log, enfuse_stack.log
- align_exit_code.txt, stack_exit_code.txt
- run_align_image_stack.bat, run_enfuse_stack.bat

On a fully successful run, temporary data and generated diagnostics are removed.
If alignment, stacking, catalog import, or cleanup fails, logs and temporary
files are kept for troubleshooting.

Notes:
- The plugin asks Lightroom to render to the same folder as the original photos,
  using a stack_temp_YYYYMMDD_HHMMSS subfolder. The final stack is written to
  the parent of that folder.
- The final stacked image is imported into the catalog. Lightroom SDK stack
  grouping can vary by version and catalog state, so this first version imports
  the result but does not forcibly group it with the source photos.
