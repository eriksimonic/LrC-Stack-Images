local LrView = import 'LrView'
local LrBinding = import 'LrBinding'
local LrDialogs = import 'LrDialogs'
local LrPathUtils = import 'LrPathUtils'
local LrFileUtils = import 'LrFileUtils'
local LrTasks = import 'LrTasks'
local LrProgressScope = import 'LrProgressScope'
local LrApplication = import 'LrApplication'

local bind = LrView.bind

local exportServiceProvider = {}

exportServiceProvider.exportPresetFields = {
    { key = 'huginBinPath', default = '' },
    { key = 'alignToolPath', default = '' },
    { key = 'stackToolPath', default = '' },
    { key = 'ffmpegToolPath', default = 'ffmpeg' },
    { key = 'runAlignment', default = true },
    { key = 'stackRunStamp', default = '' },
    { key = 'useTrueAverageStack', default = true },
    { key = 'enfuseExposureWeight', default = 0 },
    { key = 'enfuseSaturationWeight', default = 0 },
    { key = 'enfuseContrastWeight', default = 0 },
    { key = 'enfuseEntropyWeight', default = 0 },
    { key = 'enfuseUseHardMask', default = false },
    { key = 'enfuseExtraArgs', default = '' },
    { key = 'deleteTemporaryFiles', default = true },
    { key = 'overwriteOutput', default = true },
}

local PLUGIN_VERSION = '1.0'
local WINGET_COMMAND = 'winget install --id Hugin.Hugin -e'
local ALIGN_TOOL_NAME = 'align_image_stack.exe'
local STACK_TOOL_NAME = 'enfuse.exe'
local FFMPEG_TOOL_NAME = 'ffmpeg.exe'
local COMMON_HUGIN_BIN_PATHS = {
    'C:\\Program Files\\Hugin\\bin',
    'C:\\Program Files (x86)\\Hugin\\bin',
}

exportServiceProvider.allowFileFormats = { 'TIFF' }
exportServiceProvider.hideSections = {
    'fileNaming',
    'video',
    'outputSharpening',
    'watermarking',
}
exportServiceProvider.hidePrintResolution = true
exportServiceProvider.canExportVideo = false

local function isBlank(value)
    return value == nil or tostring(value):match('^%s*$') ~= nil
end

local function quote(path)
    path = tostring(path)
    path = path:gsub('"', '\\"')
    return '"' .. path .. '"'
end

local function normalizePath(path)
    if isBlank(path) then return nil end
    return LrPathUtils.standardizePath(tostring(path))
end

local function childExecutable(folder, executableName)
    if isBlank(folder) then return nil end
    return LrPathUtils.child(normalizePath(folder), executableName)
end

local function findDefaultHuginBinPath()
    for _, path in ipairs(COMMON_HUGIN_BIN_PATHS) do
        if LrFileUtils.exists(childExecutable(path, STACK_TOOL_NAME)) then
            return path
        end
    end
    return ''
end

local function resolveToolPath(configuredToolPath, huginBinPath, executableName, pathCommandName)
    if not isBlank(configuredToolPath) then
        return tostring(configuredToolPath)
    end

    local fromConfiguredBin = childExecutable(huginBinPath, executableName)
    if fromConfiguredBin and LrFileUtils.exists(fromConfiguredBin) then
        return fromConfiguredBin
    end

    for _, binPath in ipairs(COMMON_HUGIN_BIN_PATHS) do
        local candidate = childExecutable(binPath, executableName)
        if LrFileUtils.exists(candidate) then
            return candidate
        end
    end

    return pathCommandName
end

local function sanitizeFilenameStem(name)
    name = tostring(name)
    name = name:gsub('%.[^.]*$', '')
    name = name:gsub('[\\/:*?"<>|]', '_')
    name = name:gsub('^%s+', ''):gsub('%s+$', '')
    if isBlank(name) then name = 'stacked_image' end
    return name
end

local function timestamp()
    return os.date('%Y%m%d_%H%M%S')
end

local function numberOrDefault(value, default)
    local number = tonumber(value)
    if number == nil then return default end
    if number < 0 then return 0 end
    return number
end

local function getPathFromPhoto(photo)
    if photo then
        local catalog = LrApplication.activeCatalog()
        local ok, path = pcall(function()
            local result = nil
            catalog:withReadAccessDo('Read source photo path', function()
                result = photo:getRawMetadata('path')
            end)
            return result
        end)
        if ok and not isBlank(path) then
            return normalizePath(path)
        end
    end
    return nil
end

local function getPhotoPath(rendition, fallbackPhotos, index)
    local path = nil

    if rendition then
        path = getPathFromPhoto(rendition.photo)
        if path then return path end

        local okPhotoMethod, photoFromMethod = pcall(function()
            return rendition:photo()
        end)
        path = okPhotoMethod and getPathFromPhoto(photoFromMethod) or nil
        if path then return path end

        local okGetPhoto, photoFromGetPhoto = pcall(function()
            return rendition:getPhoto()
        end)
        path = okGetPhoto and getPathFromPhoto(photoFromGetPhoto) or nil
        if path then return path end
    end

    if fallbackPhotos and fallbackPhotos[index] then
        path = getPathFromPhoto(fallbackPhotos[index])
        if path then return path end
    end

    return nil
end

local function appendPhotoCandidates(target, value)
    if not value then return end
    if type(value) == 'table' then
        for _, photo in ipairs(value) do
            target[#target + 1] = photo
        end
    else
        target[#target + 1] = value
    end
end

local function collectFallbackPhotos(exportContext)
    local photos = {}
    local catalog = LrApplication.activeCatalog()

    pcall(function()
        catalog:withReadAccessDo('Read selected photos', function()
            appendPhotoCandidates(photos, catalog:getTargetPhotos())
        end)
    end)

    pcall(function()
        catalog:withReadAccessDo('Read selected photo', function()
            appendPhotoCandidates(photos, catalog:getTargetPhoto())
        end)
    end)

    local exportSession = exportContext and exportContext.exportSession
    if exportSession then
        appendPhotoCandidates(photos, exportSession.photos)
        appendPhotoCandidates(photos, exportSession.photo)

        pcall(function()
            appendPhotoCandidates(photos, exportSession:getPhotos())
        end)

        pcall(function()
            appendPhotoCandidates(photos, exportSession:photos())
        end)
    end

    return photos
end

local function tableKeys(value)
    if type(value) ~= 'table' then return type(value) end
    local keys = {}
    for key, _ in pairs(value) do
        keys[#keys + 1] = tostring(key)
    end
    table.sort(keys)
    return table.concat(keys, ', ')
end

local function buildOutputFilename(firstRenderedPath, stamp)
    local sourceName = LrPathUtils.leafName(firstRenderedPath) or 'stacked_image'
    return sanitizeFilenameStem(sourceName) .. '_stack_' .. stamp .. '.tif'
end

local function buildWorkDirName(stamp)
    return 'stack_temp_' .. stamp
end

local function chooseFile(title, propertyTable, key)
    local result = LrDialogs.runOpenPanel {
        title = title,
        canChooseFiles = true,
        canChooseDirectories = false,
        allowsMultipleSelection = false,
    }
    if result and result[1] then
        propertyTable[key] = result[1]
    end
end

local function chooseFolder(title, propertyTable, key)
    local result = LrDialogs.runOpenPanel {
        title = title,
        canChooseFiles = false,
        canChooseDirectories = true,
        allowsMultipleSelection = false,
    }
    if result and result[1] then
        propertyTable[key] = result[1]
    end
end

function exportServiceProvider.startDialog(propertyTable)
    if isBlank(propertyTable.huginBinPath) then propertyTable.huginBinPath = findDefaultHuginBinPath() end
    if isBlank(propertyTable.ffmpegToolPath) then propertyTable.ffmpegToolPath = 'ffmpeg' end
    if propertyTable.runAlignment == nil then propertyTable.runAlignment = true end
    if propertyTable.useTrueAverageStack == nil then propertyTable.useTrueAverageStack = true end
    if propertyTable.enfuseExposureWeight == nil then propertyTable.enfuseExposureWeight = 0 end
    if propertyTable.enfuseSaturationWeight == nil then propertyTable.enfuseSaturationWeight = 0 end
    if propertyTable.enfuseContrastWeight == nil then propertyTable.enfuseContrastWeight = 0 end
    if propertyTable.enfuseEntropyWeight == nil then propertyTable.enfuseEntropyWeight = 0 end
    if propertyTable.enfuseUseHardMask == nil then propertyTable.enfuseUseHardMask = false end
    if propertyTable.enfuseExtraArgs == nil then propertyTable.enfuseExtraArgs = '' end
    if propertyTable.deleteTemporaryFiles == nil then propertyTable.deleteTemporaryFiles = true end
    if propertyTable.overwriteOutput == nil then propertyTable.overwriteOutput = true end
end

function exportServiceProvider.sectionsForBottomOfDialog(f, propertyTable)
    return {
        {
            title = 'Image Stacker',
            synopsis = 'first image name + stack + date/time',
            f:row {
                f:static_text { title = 'Hugin bin folder', width = 140 },
                f:edit_field { value = bind 'huginBinPath', width_in_chars = 55 },
                f:push_button {
                    title = 'Browse...',
                    action = function() chooseFolder('Choose Hugin bin folder', propertyTable, 'huginBinPath') end,
                },
            },
            f:row {
                f:static_text { title = 'Alignment tool override', width = 140 },
                f:edit_field { value = bind 'alignToolPath', width_in_chars = 55 },
                f:push_button {
                    title = 'Browse...',
                    action = function() chooseFile('Choose align_image_stack.exe', propertyTable, 'alignToolPath') end,
                },
            },
            f:row {
                f:static_text { title = 'Stacking tool override', width = 140 },
                f:edit_field { value = bind 'stackToolPath', width_in_chars = 55 },
                f:push_button {
                    title = 'Browse...',
                    action = function() chooseFile('Choose enfuse.exe', propertyTable, 'stackToolPath') end,
                },
            },
            f:row {
                f:static_text { title = 'FFmpeg tool', width = 140 },
                f:edit_field { value = bind 'ffmpegToolPath', width_in_chars = 55 },
                f:push_button {
                    title = 'Browse...',
                    action = function() chooseFile('Choose ffmpeg.exe', propertyTable, 'ffmpegToolPath') end,
                },
            },
            f:row {
                f:checkbox { title = 'Run alignment before stacking', value = bind 'runAlignment' },
            },
            f:row {
                f:checkbox {
                    title = 'Use Photoshop Lighten / luminosity stack',
                    value = bind 'useTrueAverageStack',
                },
                f:static_text {
                    title = 'Uses FFmpeg Lighten blending, like Photoshop layer Lighten stacking. This keeps the brightest pixel contribution instead of averaging frames.',
                    width_in_chars = 75,
                },
            },
            f:row {
                f:static_text { title = 'Exposure weight', width = 140 },
                f:edit_field { value = bind 'enfuseExposureWeight', width_in_chars = 8 },
                f:static_text {
                    title = '0 for neutral stack; higher values favor locally well-exposed pixels and may create halos.',
                    width_in_chars = 75,
                },
            },
            f:row {
                f:static_text { title = 'Saturation weight', width = 140 },
                f:edit_field { value = bind 'enfuseSaturationWeight', width_in_chars = 8 },
                f:static_text {
                    title = '0 ignores color saturation; higher values favor more saturated pixels.',
                    width_in_chars = 75,
                },
            },
            f:row {
                f:static_text { title = 'Contrast weight', width = 140 },
                f:edit_field { value = bind 'enfuseContrastWeight', width_in_chars = 8 },
                f:static_text {
                    title = '0 ignores local contrast; higher values behave more like focus/contrast fusion.',
                    width_in_chars = 75,
                },
            },
            f:row {
                f:static_text { title = 'Entropy weight', width = 140 },
                f:edit_field { value = bind 'enfuseEntropyWeight', width_in_chars = 8 },
                f:static_text {
                    title = '0 ignores local detail entropy; use carefully because it can change faint nebulosity.',
                    width_in_chars = 75,
                },
            },
            f:row {
                f:checkbox {
                    title = 'Use enfuse hard mask',
                    value = bind 'enfuseUseHardMask',
                },
                f:static_text {
                    title = 'Chooses winning pixels more abruptly; useful for focus stacks, usually off for luminosity stacks.',
                    width_in_chars = 75,
                },
            },
            f:row {
                f:static_text { title = 'Extra enfuse args', width = 140 },
                f:edit_field { value = bind 'enfuseExtraArgs', width_in_chars = 55 },
            },
            f:row {
                f:static_text {
                   title = "Recommended luminosity/lighten stack: Photoshop Lighten on. Enfuse exposure fusion: Lighten off, exposure 1, others 0. Focus-like stack: Lighten off, contrast 1, hard mask on.",                    width_in_chars = 90,
                   height_in_lines = 3,
                },
            },
            f:row {
                f:checkbox { title = 'Overwrite existing stacked TIFF', value = bind 'overwriteOutput' },
                f:checkbox { title = 'Delete temporary files after success', value = bind 'deleteTemporaryFiles' },
            },
            f:row {
                f:static_text {
                    title = "Use Lightroom's Export Location section to choose Same folder as original photo and a stack_temp_<date time> subfolder. The final stack is written to that folder's parent.",
                    width_in_chars = 90,
                    height_in_lines = 2,
                },
            },
            f:row {
                f:static_text {
                    title = "Leave tool overrides blank to use the Hugin bin folder, common Hugin install folders, or PATH. If Hugin is missing, install with: " .. WINGET_COMMAND,
                    width_in_chars = 90,
                    height_in_lines = 2,
                },
            },
        },
    }
end

function exportServiceProvider.updateExportSettings(exportSettings)
    local stamp = timestamp()
    exportSettings.LR_format = 'TIFF'
    exportSettings.LR_tiff_bitDepth = 16
    exportSettings.LR_tiff_compressionMethod = 'compressionMethod_None'
    exportSettings.LR_export_useSubfolder = true
    exportSettings.LR_export_destinationPathSuffix = buildWorkDirName(stamp)
    exportSettings.stackRunStamp = stamp
end

local function writeTextFile(path, text)
    local file, message = io.open(path, 'w')
    if not file then
        error('Could not write file: ' .. tostring(path) .. '\n' .. tostring(message))
    end
    file:write(text)
    file:close()
end

local function readTextFile(path)
    local file = io.open(path, 'r')
    if not file then return nil end
    local text = file:read('*a')
    file:close()
    return text
end

local function readExitCode(exitPath)
    local text = readTextFile(exitPath)
    if not text then return nil end
    return tonumber(text:match('(-?%d+)'))
end

local function finishProgressScope(scope)
    if scope then
        pcall(function() scope:done() end)
    end
end

local function deleteFileSafely(path)
    local ok = pcall(function()
        if LrFileUtils.exists(path) then
            LrFileUtils.delete(path)
        end
    end)
    return ok and not LrFileUtils.exists(path)
end

local function isDirectoryPath(path)
    local ok, entries = pcall(function()
        return LrFileUtils.directoryEntries(path)
    end)
    return ok and entries ~= nil
end

local function ensureDirectory(path)
    if not LrFileUtils.exists(path) then
        local ok = LrFileUtils.createDirectory(path)
        if ok == false and not LrFileUtils.exists(path) then
            error('Could not create folder:\n' .. tostring(path))
        end
    end
end

local function executableExists(toolPath)
    if isBlank(toolPath) then return false end
    toolPath = tostring(toolPath)
    if toolPath:find('[\\/]') then
        return LrFileUtils.exists(toolPath)
    end
    local result = LrTasks.execute('cmd.exe /C where ' .. quote(toolPath) .. ' >nul 2>&1')
    return result == 0
end

local function requireTool(toolPath, label)
    if executableExists(toolPath) then return end

    local message = label .. ' was not found:\n' .. tostring(toolPath) ..
        '\n\nInstall Hugin command-line tools with:\n\n' .. WINGET_COMMAND ..
        '\n\nThen restart Lightroom Classic, choose the Hugin bin folder, or browse to the executable in this export dialog.'
    LrDialogs.message('Image Stacker tool missing', message, 'critical')
    error(label .. ' is not installed or was not found. Install with: ' .. WINGET_COMMAND)
end

local function waitForExit(exitPath, progressScope, title, cancelScope)
    local exitCode = readExitCode(exitPath)
    local tick = 0
    while exitCode == nil do
        if (progressScope and progressScope:isCanceled()) or (cancelScope and cancelScope:isCanceled()) then
            error(title .. ' canceled while external tool was running.')
        end

        tick = tick + 1
        local dots = string.rep('.', (tick % 4))
        if progressScope then
            progressScope:setCaption(title .. dots)
        end

        LrTasks.sleep(0.5)
        exitCode = readExitCode(exitPath)
    end
    return exitCode
end

local function copyToWorkFile(sourcePath, targetPath)
    if LrFileUtils.exists(targetPath) then
        LrFileUtils.delete(targetPath)
    end

    local copyResult = LrFileUtils.copy(sourcePath, targetPath)
    if copyResult == false or not LrFileUtils.exists(targetPath) then
        local fallbackCommand = 'cmd.exe /C copy /Y ' .. quote(sourcePath) .. ' ' .. quote(targetPath)
        local fallbackResult = LrTasks.execute(fallbackCommand)
        if fallbackResult ~= 0 or not LrFileUtils.exists(targetPath) then
            error('Could not copy rendered TIFF to working file:\n' .. tostring(sourcePath) .. '\n->\n' .. tostring(targetPath) .. '\nFallback copy exit code: ' .. tostring(fallbackResult))
        end
    end
end

local function writeAlignBatch(p)
    local logPath = LrPathUtils.child(p.workDir, 'align_image_stack.log')
    local exitPath = LrPathUtils.child(p.workDir, 'align_exit_code.txt')
    local batPath = LrPathUtils.child(p.workDir, 'run_align_image_stack.bat')
    local alignedPrefix = LrPathUtils.child(p.alignedDir, 'aligned_')

    local command = quote(p.alignToolPath) ..
        ' -m -a ' .. quote(alignedPrefix) ..
        ' ' .. table.concat(p.inputFilesQuoted, ' ')

    local bat = table.concat({
        '@echo off',
        'setlocal',
        'set "LOG=' .. logPath .. '"',
        'set "EXITFILE=' .. exitPath .. '"',
        'if exist "%EXITFILE%" del /q "%EXITFILE%" >nul 2>&1',
        'echo ===== Lightroom Image Stacker Alignment ===== > "%LOG%"',
        'echo Date: %DATE% %TIME% >> "%LOG%"',
        'echo Working directory: ' .. p.workDir .. ' >> "%LOG%"',
        'echo Aligned output prefix: ' .. alignedPrefix .. ' >> "%LOG%"',
        'echo Command: >> "%LOG%"',
        'echo ' .. command:gsub('%%', '%%%%') .. ' >> "%LOG%"',
        'echo. >> "%LOG%"',
        command .. ' >> "%LOG%" 2>&1',
        'set "ALIGN_EXIT=%ERRORLEVEL%"',
        'echo. >> "%LOG%"',
        'echo align_image_stack exit code: %ALIGN_EXIT% >> "%LOG%"',
        '> "%EXITFILE%" echo %ALIGN_EXIT%',
        'exit /b %ALIGN_EXIT%',
    }, '\r\n')

    writeTextFile(batPath, bat)
    return 'cmd.exe /C start "" /B ' .. quote(batPath), logPath, batPath, exitPath, alignedPrefix
end

local function writeStackBatch(p)
    local logPath = LrPathUtils.child(p.workDir, 'enfuse_stack.log')
    local exitPath = LrPathUtils.child(p.workDir, 'stack_exit_code.txt')
    local batPath = LrPathUtils.child(p.workDir, 'run_enfuse_stack.bat')
    local outputCheck = ''

    if not p.overwriteOutput then
        outputCheck = 'if exist "%OUTPUT%" (\r\n  echo ERROR: Output already exists and overwrite is disabled. >> "%LOG%"\r\n  > "%EXITFILE%" echo 10\r\n  exit /b 10\r\n)'
    else
        outputCheck = 'if exist "%OUTPUT%" del /q "%OUTPUT%" >> "%LOG%" 2>&1'
    end

    local hardMaskArg = p.enfuseUseHardMask and ' --hard-mask' or ''
    local extraArgs = isBlank(p.enfuseExtraArgs) and '' or (' ' .. tostring(p.enfuseExtraArgs))

    local command = quote(p.stackToolPath) ..
        ' --output=' .. quote(p.outputPath) ..
        ' --exposure-weight=' .. tostring(p.enfuseExposureWeight) ..
        ' --saturation-weight=' .. tostring(p.enfuseSaturationWeight) ..
        ' --contrast-weight=' .. tostring(p.enfuseContrastWeight) ..
        ' --entropy-weight=' .. tostring(p.enfuseEntropyWeight) ..
        hardMaskArg ..
        extraArgs ..
        ' ' ..
        table.concat(p.inputFilesQuoted, ' ')

    local bat = table.concat({
        '@echo off',
        'setlocal',
        'set "LOG=' .. logPath .. '"',
        'set "EXITFILE=' .. exitPath .. '"',
        'set "OUTPUT=' .. p.outputPath .. '"',
        'if exist "%EXITFILE%" del /q "%EXITFILE%" >nul 2>&1',
        'echo ===== Lightroom Image Stacker Luminosity Stack ===== > "%LOG%"',
        'echo Date: %DATE% %TIME% >> "%LOG%"',
        'echo Working directory: ' .. p.workDir .. ' >> "%LOG%"',
        'echo Output: %OUTPUT% >> "%LOG%"',
        'echo Command: >> "%LOG%"',
        'echo ' .. command:gsub('%%', '%%%%') .. ' >> "%LOG%"',
        'echo. >> "%LOG%"',
        outputCheck,
        command .. ' >> "%LOG%" 2>&1',
        'set "STACK_EXIT=%ERRORLEVEL%"',
        'echo. >> "%LOG%"',
        'echo enfuse exit code: %STACK_EXIT% >> "%LOG%"',
        'if not "%STACK_EXIT%"=="0" (',
        '  > "%EXITFILE%" echo %STACK_EXIT%',
        '  exit /b %STACK_EXIT%',
        ')',
        'if not exist "%OUTPUT%" (',
        '  echo ERROR: enfuse returned success but output file was not found. >> "%LOG%"',
        '  > "%EXITFILE%" echo 2',
        '  exit /b 2',
        ')',
        'for %%A in ("%OUTPUT%") do if %%~zA LSS 1 (',
        '  echo ERROR: Output file exists but is empty. >> "%LOG%"',
        '  > "%EXITFILE%" echo 3',
        '  exit /b 3',
        ')',
        'for %%A in ("%OUTPUT%") do echo Output size: %%~zA bytes >> "%LOG%"',
        '> "%EXITFILE%" echo 0',
        'exit /b 0',
    }, '\r\n')

    writeTextFile(batPath, bat)
    return 'cmd.exe /C start "" /B ' .. quote(batPath), logPath, batPath, exitPath
end

local function repeatWeights(count)
    local weights = {}
    for i = 1, count do
        weights[#weights + 1] = '1'
    end
    return table.concat(weights, ' ')
end

local function repeatFilterWeights(count)
    local weights = {}
    for i = 1, count do
        weights[#weights + 1] = '1'
    end
    return table.concat(weights, '\\ ')
end

local function buildAverageBlendCommand(p)
    local inputs = {}
    for _, path in ipairs(p.inputPaths) do
        inputs[#inputs + 1] = ' -i ' .. quote(path)
    end

    local inputLabels = {}
    for index = 1, #p.inputPaths do
        inputLabels[#inputLabels + 1] = '[' .. tostring(index - 1) .. ':v]'
    end
    local filter = table.concat(inputLabels, '') ..
        'mix=inputs=' .. tostring(#p.inputPaths) ..
        ':weights=' .. repeatFilterWeights(#p.inputPaths) ..
        ':scale=1' ..
        '[avg]'

    return quote(p.ffmpegToolPath) ..
        ' -hide_banner -y' ..
        table.concat(inputs, '') ..
        ' -filter_complex ' .. quote(filter) ..
        ' -map ' .. quote('[avg]') ..
        ' -frames:v 1 ' .. quote(p.outputPath)
end

local function writeAverageStackBatch(p)
    local logPath = LrPathUtils.child(p.workDir, 'ffmpeg_average_stack.log')
    local exitPath = LrPathUtils.child(p.workDir, 'average_exit_code.txt')
    local batPath = LrPathUtils.child(p.workDir, 'run_ffmpeg_average_stack.bat')
    local outputCheck = ''

    if not p.overwriteOutput then
        outputCheck = 'if exist "%OUTPUT%" (\r\n  echo ERROR: Output already exists and overwrite is disabled. >> "%LOG%"\r\n  > "%EXITFILE%" echo 10\r\n  exit /b 10\r\n)'
    else
        outputCheck = 'if exist "%OUTPUT%" del /q "%OUTPUT%" >> "%LOG%" 2>&1'
    end

    local frameCount = tonumber(p.frameCount) or 1
    local command = buildAverageBlendCommand(p)
    local batchCommand = command:gsub('%%', '%%%%')

    local bat = table.concat({
        '@echo off',
        'setlocal',
        'set "LOG=' .. logPath .. '"',
        'set "EXITFILE=' .. exitPath .. '"',
        'set "OUTPUT=' .. p.outputPath .. '"',
        'if exist "%EXITFILE%" del /q "%EXITFILE%" >nul 2>&1',
        'echo ===== Lightroom Image Stacker True Average Stack ===== > "%LOG%"',
        'echo Date: %DATE% %TIME% >> "%LOG%"',
        'echo Working directory: ' .. p.workDir .. ' >> "%LOG%"',
        'echo Output: %OUTPUT% >> "%LOG%"',
        'echo Frame count: ' .. tostring(frameCount) .. ' >> "%LOG%"',
        'echo Command: >> "%LOG%"',
        'echo ' .. batchCommand .. ' >> "%LOG%"',
        'echo. >> "%LOG%"',
        outputCheck,
        batchCommand .. ' >> "%LOG%" 2>&1',
        'set "AVERAGE_EXIT=%ERRORLEVEL%"',
        'echo. >> "%LOG%"',
        'echo ffmpeg average stack exit code: %AVERAGE_EXIT% >> "%LOG%"',
        'if not "%AVERAGE_EXIT%"=="0" (',
        '  > "%EXITFILE%" echo %AVERAGE_EXIT%',
        '  exit /b %AVERAGE_EXIT%',
        ')',
        'if not exist "%OUTPUT%" (',
        '  echo ERROR: ffmpeg returned success but output file was not found. >> "%LOG%"',
        '  > "%EXITFILE%" echo 2',
        '  exit /b 2',
        ')',
        'for %%A in ("%OUTPUT%") do if %%~zA LSS 1 (',
        '  echo ERROR: Output file exists but is empty. >> "%LOG%"',
        '  > "%EXITFILE%" echo 3',
        '  exit /b 3',
        ')',
        'for %%A in ("%OUTPUT%") do echo Output size: %%~zA bytes >> "%LOG%"',
        '> "%EXITFILE%" echo 0',
        'exit /b 0',
    }, '\r\n')

    writeTextFile(batPath, bat)
    return 'cmd.exe /C start "" /B ' .. quote(batPath), logPath, batPath, exitPath
end

local function listExistingAlignedFiles(alignedDir)
    local paths = {}
    local entries = LrFileUtils.files(alignedDir)
    if entries then
        for path in entries do
            local leaf = LrPathUtils.leafName(path)
            if leaf and leaf:lower():match('^aligned_.*%.tiff?$') then
                paths[#paths + 1] = path
            end
        end
    end
    table.sort(paths)
    return paths
end

local function prepareAverageInputSequence(inputPaths, averageInputDir)
    ensureDirectory(averageInputDir)
    local existingFiles = LrFileUtils.files(averageInputDir)
    if existingFiles then
        for path in existingFiles do
            deleteFileSafely(path)
        end
    end

    for index, path in ipairs(inputPaths) do
        local targetPath = LrPathUtils.child(averageInputDir, string.format('input_%05d.tif', index))
        copyToWorkFile(path, targetPath)
    end
end

local function importStackedImage(outputPath)
    local catalog = LrApplication.activeCatalog()
    local importedPhoto = nil
    catalog:withWriteAccessDo('Import stacked image', function()
        importedPhoto = catalog:addPhoto(outputPath)
    end)
    return importedPhoto
end

local function cleanupDirectoryTree(path, failures)
    if not LrFileUtils.exists(path) then return end

    local files = LrFileUtils.files(path)
    if files then
        for filePath in files do
            if not deleteFileSafely(filePath) then
                failures[#failures + 1] = filePath
            end
        end
    end

    local directories = LrFileUtils.directoryEntries(path)
    if directories then
        for childPath in directories do
            if isDirectoryPath(childPath) then
                cleanupDirectoryTree(childPath, failures)
            end
        end
    end

    if LrFileUtils.exists(path) then
        local ok = pcall(function() LrFileUtils.delete(path) end)
        if not ok or LrFileUtils.exists(path) then
            failures[#failures + 1] = path
        end
    end
end

local function cleanupPaths(paths)
    local failures = {}
    for _, path in ipairs(paths) do
        if LrFileUtils.exists(path) then
            if isDirectoryPath(path) then
                cleanupDirectoryTree(path, failures)
            else
                if not deleteFileSafely(path) then
                    failures[#failures + 1] = path
                end
            end
        end
    end
    return failures
end

function exportServiceProvider.processRenderedPhotos(functionContext, exportContext)
    local propertyTable = exportContext.propertyTable
    local stackToolPath = resolveToolPath(propertyTable.stackToolPath, propertyTable.huginBinPath, STACK_TOOL_NAME, 'enfuse')
    local alignToolPath = resolveToolPath(propertyTable.alignToolPath, propertyTable.huginBinPath, ALIGN_TOOL_NAME, 'align_image_stack')
    local ffmpegToolPath = isBlank(propertyTable.ffmpegToolPath) and 'ffmpeg' or tostring(propertyTable.ffmpegToolPath)
    local stamp = isBlank(propertyTable.stackRunStamp) and timestamp() or tostring(propertyTable.stackRunStamp)
    local useTrueAverageStack = propertyTable.useTrueAverageStack == true
    local enfuseExposureWeight = numberOrDefault(propertyTable.enfuseExposureWeight, 0)
    local enfuseSaturationWeight = numberOrDefault(propertyTable.enfuseSaturationWeight, 0)
    local enfuseContrastWeight = numberOrDefault(propertyTable.enfuseContrastWeight, 0)
    local enfuseEntropyWeight = numberOrDefault(propertyTable.enfuseEntropyWeight, 0)
    local enfuseUseHardMask = propertyTable.enfuseUseHardMask == true
    local enfuseExtraArgs = tostring(propertyTable.enfuseExtraArgs or '')

    if useTrueAverageStack then
        requireTool(ffmpegToolPath, 'True average stacking tool ffmpeg')
    else
        requireTool(stackToolPath, 'Stacking tool enfuse')
    end
    if propertyTable.runAlignment then
        requireTool(alignToolPath, 'Alignment tool align_image_stack')
    end

    local progressScope = exportContext:configureProgress {
        title = 'Image Stacker Export',
        renderPortion = 0.60,
    }

    local fallbackPhotos = collectFallbackPhotos(exportContext)

    local workFiles = {}
    local sourceRenderedFiles = {}
    local completed = 0
    local total = exportContext.exportSession:countRenditions()
    local actualExportFolder = nil
    local sourceFolder = nil
    local firstSourcePath = nil
    local firstRenderedPath = nil
    local workDir = nil
    local originalsDir = nil
    local alignedDir = nil
    local outputPath = nil

    progressScope:setCaption('Rendering temporary TIFF files from Lightroom...')

    for _, rendition in exportContext:renditions { stopIfCanceled = true } do
        if progressScope:isCanceled() then
            error('Export canceled.')
        end

        local sourcePath = getPhotoPath(rendition, fallbackPhotos, completed + 1)

        local success, renderedPathOrMessage = rendition:waitForRender()
        if not success then
            error('Lightroom render failed: ' .. tostring(renderedPathOrMessage))
        end

        local renderedPath = normalizePath(renderedPathOrMessage)
        local renderedFolder = normalizePath(LrPathUtils.parent(renderedPath))

        if not actualExportFolder then
            actualExportFolder = renderedFolder
            firstRenderedPath = renderedPath
            if sourcePath then firstSourcePath = sourcePath end

            if LrPathUtils.leafName(actualExportFolder) == buildWorkDirName(stamp) then
                sourceFolder = normalizePath(LrPathUtils.parent(actualExportFolder))
            elseif sourcePath then
                sourceFolder = normalizePath(LrPathUtils.parent(sourcePath))
            else
                local sourceLookupDiagnosticPath = LrPathUtils.child(actualExportFolder, 'image_stacker_source_lookup_failed.txt')
                writeTextFile(sourceLookupDiagnosticPath,
                    'Could not determine original source folder.\n\n' ..
                    'Plugin version:\n' .. PLUGIN_VERSION .. '\n\n' ..
                    'Expected Lightroom render folder name:\n' .. buildWorkDirName(stamp) .. '\n\n' ..
                    'Temporary render folder:\n' .. tostring(actualExportFolder) .. '\n\n' ..
                    'First rendered file:\n' .. tostring(firstRenderedPath) .. '\n\n' ..
                    'Fallback photo candidate count:\n' .. tostring(#fallbackPhotos) .. '\n\n' ..
                    'Rendition type:\n' .. tostring(type(rendition)) .. '\n\n' ..
                    'Rendition keys:\n' .. tableKeys(rendition) .. '\n\n' ..
                    'Export session type:\n' .. tostring(type(exportContext and exportContext.exportSession)) .. '\n\n' ..
                    'Export session keys:\n' .. tableKeys(exportContext and exportContext.exportSession) .. '\n\n' ..
                    'Property table keys:\n' .. tableKeys(propertyTable) .. '\n'
                )
                error('Could not determine the original source folder. Lightroom rendered to:\n' .. tostring(actualExportFolder) .. '\n\nExpected a folder named:\n' .. buildWorkDirName(stamp) .. '\n\nThis usually means Lightroom did not honor the same-folder export destination setting.')
            end
            outputPath = LrPathUtils.child(sourceFolder, buildOutputFilename(firstSourcePath or firstRenderedPath, stamp))
            workDir = actualExportFolder
            originalsDir = LrPathUtils.child(workDir, 'originals')
            alignedDir = LrPathUtils.child(workDir, 'aligned')
            ensureDirectory(workDir)
            ensureDirectory(originalsDir)
            ensureDirectory(alignedDir)
        elseif renderedFolder ~= actualExportFolder then
            error('Lightroom rendered files into more than one folder. This plugin requires one export folder only.\nFirst folder:\n' .. tostring(actualExportFolder) .. '\nOther folder:\n' .. tostring(renderedFolder))
        end

        local framePath = LrPathUtils.child(originalsDir, string.format('input_%05d.tif', completed + 1))
        copyToWorkFile(renderedPath, framePath)
        sourceRenderedFiles[#sourceRenderedFiles + 1] = renderedPath
        workFiles[#workFiles + 1] = framePath

        completed = completed + 1
        progressScope:setPortionComplete(completed, total)
    end

    if #workFiles < 2 then
        error('Image stacking needs at least two rendered photos.')
    end

    local diagnosticPath = LrPathUtils.child(workDir, 'image_stacker_diagnostic.txt')
    writeTextFile(diagnosticPath,
        'Plugin version:\n' .. PLUGIN_VERSION .. '\n\n' ..
        'First selected source file, if available:\n' .. tostring(firstSourcePath or '') .. '\n\n' ..
        'First rendered file:\n' .. tostring(firstRenderedPath) .. '\n\n' ..
        'Source/output folder:\n' .. tostring(sourceFolder) .. '\n\n' ..
        'Lightroom stack_temp render folder:\n' .. tostring(actualExportFolder) .. '\n\n' ..
        'Stale/nominal Lightroom property LR_export_destinationPathPrefix:\n' .. tostring(propertyTable.LR_export_destinationPathPrefix or '') .. '\n\n' ..
        'Run alignment:\n' .. tostring(propertyTable.runAlignment) .. '\n\n' ..
        'Configured Hugin bin folder:\n' .. tostring(propertyTable.huginBinPath or '') .. '\n\n' ..
        'Configured alignment tool override:\n' .. tostring(propertyTable.alignToolPath or '') .. '\n\n' ..
        'Configured stacking tool override:\n' .. tostring(propertyTable.stackToolPath or '') .. '\n\n' ..
        'Resolved alignment tool:\n' .. tostring(alignToolPath or '') .. '\n\n' ..
        'Resolved stacking tool:\n' .. tostring(stackToolPath or '') .. '\n\n' ..
        'Resolved ffmpeg tool:\n' .. tostring(ffmpegToolPath or '') .. '\n\n' ..
        'Use true average stack:\n' .. tostring(useTrueAverageStack) .. '\n\n' ..
        'Enfuse exposure weight:\n' .. tostring(enfuseExposureWeight) .. '\n\n' ..
        'Enfuse saturation weight:\n' .. tostring(enfuseSaturationWeight) .. '\n\n' ..
        'Enfuse contrast weight:\n' .. tostring(enfuseContrastWeight) .. '\n\n' ..
        'Enfuse entropy weight:\n' .. tostring(enfuseEntropyWeight) .. '\n\n' ..
        'Enfuse hard mask:\n' .. tostring(enfuseUseHardMask) .. '\n\n' ..
        'Extra enfuse args:\n' .. tostring(enfuseExtraArgs) .. '\n\n' ..
        'Output path:\n' .. tostring(outputPath) .. '\n\n' ..
        'Working TIFFs:\n' .. table.concat(workFiles, '\n') .. '\n'
    )

    local stackInputs = workFiles

    if propertyTable.runAlignment then
        progressScope:setCaption('Starting align_image_stack...')
        progressScope:setPortionComplete(60, 100)

        local quotedInputs = {}
        for _, path in ipairs(workFiles) do
            quotedInputs[#quotedInputs + 1] = quote(path)
        end

        local command, logPath, batPath, exitPath = writeAlignBatch {
            alignToolPath = alignToolPath,
            workDir = workDir,
            alignedDir = alignedDir,
            inputFilesQuoted = quotedInputs,
        }

        local alignScope = LrProgressScope {
            title = 'Image Stacker alignment',
            functionContext = functionContext,
        }
        alignScope:setCaption('align_image_stack is running...')

        local launchExitCode = LrTasks.execute(command)
        if launchExitCode ~= 0 then
            finishProgressScope(alignScope)
            LrDialogs.message('Alignment launch failed', 'Could not start align_image_stack.\n\nLaunch exit code: ' .. tostring(launchExitCode) .. '\n\nLog file:\n' .. logPath .. '\n\nBatch file:\n' .. batPath, 'critical')
            error('Alignment launch failed. See log: ' .. logPath)
        end

        local exitCode = waitForExit(exitPath, alignScope, 'align_image_stack is running', progressScope)
        finishProgressScope(alignScope)
        if exitCode ~= 0 then
            LrDialogs.message('Alignment failed', 'Exit code: ' .. tostring(exitCode) .. '\n\nTemporary files were kept.\n\nLog file:\n' .. logPath .. '\n\nBatch file:\n' .. batPath, 'critical')
            error('Alignment failed. See log: ' .. logPath)
        end

        stackInputs = listExistingAlignedFiles(alignedDir)
        if #stackInputs < 2 then
            LrDialogs.message('Alignment output missing', 'align_image_stack returned success, but fewer than two aligned TIFFs were found.\n\nLog file:\n' .. logPath, 'critical')
            error('Alignment output missing. See log: ' .. logPath)
        end

        progressScope:setCaption('Alignment complete.')
        progressScope:setPortionComplete(75, 100)
    end

    progressScope:setCaption(useTrueAverageStack and 'Starting true average stack...' or 'Starting enfuse stack...')
    progressScope:setPortionComplete(78, 100)

    local quotedStackInputs = {}
    for _, path in ipairs(stackInputs) do
        quotedStackInputs[#quotedStackInputs + 1] = quote(path)
    end

    local stackCommand, stackLogPath, stackBatPath, stackExitPath
    if useTrueAverageStack then
        stackCommand, stackLogPath, stackBatPath, stackExitPath = writeAverageStackBatch {
            ffmpegToolPath = ffmpegToolPath,
            workDir = workDir,
            inputPaths = stackInputs,
            frameCount = #stackInputs,
            outputPath = outputPath,
            overwriteOutput = propertyTable.overwriteOutput,
        }
    else
        stackCommand, stackLogPath, stackBatPath, stackExitPath = writeStackBatch {
            stackToolPath = stackToolPath,
            workDir = workDir,
            outputPath = outputPath,
            inputFilesQuoted = quotedStackInputs,
            overwriteOutput = propertyTable.overwriteOutput,
            enfuseExposureWeight = enfuseExposureWeight,
            enfuseSaturationWeight = enfuseSaturationWeight,
            enfuseContrastWeight = enfuseContrastWeight,
            enfuseEntropyWeight = enfuseEntropyWeight,
            enfuseUseHardMask = enfuseUseHardMask,
            enfuseExtraArgs = enfuseExtraArgs,
        }
    end

    local stackScope = LrProgressScope {
        title = useTrueAverageStack and 'Image Stacker true average' or 'Image Stacker enfuse blend',
        functionContext = functionContext,
    }
    stackScope:setCaption(useTrueAverageStack and 'FFmpeg is averaging the stacked TIFF...' or 'enfuse is creating the stacked TIFF...')

    local stackLaunchExitCode = LrTasks.execute(stackCommand)
    if stackLaunchExitCode ~= 0 then
        finishProgressScope(stackScope)
        LrDialogs.message('Stacking launch failed', 'Could not start the stacking tool.\n\nLaunch exit code: ' .. tostring(stackLaunchExitCode) .. '\n\nLog file:\n' .. stackLogPath .. '\n\nBatch file:\n' .. stackBatPath, 'critical')
        error('Stacking launch failed. See log: ' .. stackLogPath)
    end

    local stackExitCode = waitForExit(stackExitPath, stackScope, useTrueAverageStack and 'FFmpeg is averaging' or 'enfuse is stacking', progressScope)
    finishProgressScope(stackScope)
    if stackExitCode ~= 0 then
        LrDialogs.message('Stacking failed', 'Exit code: ' .. tostring(stackExitCode) .. '\n\nTemporary files were kept.\n\nLog file:\n' .. stackLogPath .. '\n\nBatch file:\n' .. stackBatPath, 'critical')
        error('Stacking failed. See log: ' .. stackLogPath)
    end

    if not LrFileUtils.exists(outputPath) then
        LrDialogs.message('Stacked image missing', 'The stacking tool returned success, but the output TIFF was not found.\n\nExpected output:\n' .. outputPath .. '\n\nLog file:\n' .. stackLogPath, 'critical')
        error('Stacked image missing. See log: ' .. stackLogPath)
    end

    progressScope:setCaption('Importing stacked TIFF into Lightroom catalog...')
    progressScope:setPortionComplete(94, 100)
    importStackedImage(outputPath)

    local cleanupFailures = {}
    if propertyTable.deleteTemporaryFiles then
        progressScope:setCaption('Deleting temporary Image Stacker files...')
        cleanupFailures = cleanupPaths {
            workDir,
        }

        for _, renderedPath in ipairs(sourceRenderedFiles) do
            if LrFileUtils.exists(renderedPath) and not deleteFileSafely(renderedPath) then
                cleanupFailures[#cleanupFailures + 1] = renderedPath
            end
        end
    end

    finishProgressScope(progressScope)

    if #cleanupFailures > 0 then
        local cleanupFailurePath = LrPathUtils.child(sourceFolder, 'image_stacker_cleanup_failures_' .. stamp .. '.txt')
        writeTextFile(cleanupFailurePath, table.concat(cleanupFailures, '\n') .. '\n')
        LrDialogs.message('Image stack complete, but cleanup was incomplete', 'Created and imported:\n' .. outputPath .. '\n\nSome temporary files could not be deleted. Failure list:\n' .. cleanupFailurePath, 'warning')
    else
        LrDialogs.message('Image stack complete', 'Created and imported:\n' .. outputPath, 'info')
    end
end

return exportServiceProvider
