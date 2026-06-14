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
    { key = 'ffmpegToolPath', default = 'ffmpeg' },
    { key = 'runAlignment', default = true },
    { key = 'stackRunStamp', default = '' },
    { key = 'deleteTemporaryFiles', default = true },
    { key = 'overwriteOutput', default = true },
}

local PLUGIN_VERSION = '1.3-ffmpeg-lighten-original-name-sequence'
local WINGET_COMMAND = 'winget install --id Hugin.Hugin -e'
local ALIGN_TOOL_NAME = 'align_image_stack.exe'
local LIGHTEN_CHUNK_SIZE = 16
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
        if LrFileUtils.exists(childExecutable(path, ALIGN_TOOL_NAME)) then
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

local filenameLookupDiagnostics = {}

local function recordFilenameLookup(message)
    if #filenameLookupDiagnostics < 80 then
        filenameLookupDiagnostics[#filenameLookupDiagnostics + 1] = tostring(message)
    end
end

local function readPhotoMetadata(photo, methodName, key, label)
    if not photo then
        recordFilenameLookup(label .. ': no photo object')
        return nil
    end

    local okMethod, method = pcall(function()
        return photo[methodName]
    end)

    if not okMethod or type(method) ~= 'function' then
        recordFilenameLookup(label .. ': missing method ' .. tostring(methodName) .. ' -> ' .. tostring(method))
        return nil
    end

    local catalog = LrApplication.activeCatalog()

    local okRead, valueRead = pcall(function()
        local result = nil
        catalog:withReadAccessDo(label, function()
            result = method(photo, key)
        end)
        return result
    end)

    if okRead and not isBlank(valueRead) then
        recordFilenameLookup(label .. ': read access OK -> ' .. tostring(valueRead))
        return valueRead
    end

    if not okRead then
        recordFilenameLookup(label .. ': read access failed -> ' .. tostring(valueRead))
    else
        recordFilenameLookup(label .. ': read access blank')
    end

    local okDirect, valueDirect = pcall(function()
        return method(photo, key)
    end)

    if okDirect and not isBlank(valueDirect) then
        recordFilenameLookup(label .. ': direct OK -> ' .. tostring(valueDirect))
        return valueDirect
    end

    if not okDirect then
        recordFilenameLookup(label .. ': direct failed -> ' .. tostring(valueDirect))
    else
        recordFilenameLookup(label .. ': direct blank')
    end

    return nil
end

local function getPathFromPhoto(photo)
    local path = readPhotoMetadata(photo, 'getRawMetadata', 'path', 'photo raw path')
    if not isBlank(path) then
        return normalizePath(path)
    end
    return nil
end

local function getFilenameFromPhoto(photo)
    local filename = readPhotoMetadata(photo, 'getRawMetadata', 'fileName', 'photo raw fileName')
    if not isBlank(filename) then
        return tostring(filename)
    end

    filename = readPhotoMetadata(photo, 'getFormattedMetadata', 'fileName', 'photo formatted fileName')
    if not isBlank(filename) then
        return tostring(filename)
    end

    local path = readPhotoMetadata(photo, 'getRawMetadata', 'path', 'photo raw path for filename')
    if not isBlank(path) then
        local leaf = LrPathUtils.leafName(normalizePath(path))
        if not isBlank(leaf) then
            return tostring(leaf)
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

local function getPhotoFilename(rendition, fallbackPhotos, index)
    local filename = nil

    if rendition then
        filename = getFilenameFromPhoto(rendition.photo)
        if filename then return filename end

        local okPhotoMethod, photoFromMethod = pcall(function()
            return rendition:photo()
        end)
        filename = okPhotoMethod and getFilenameFromPhoto(photoFromMethod) or nil
        if filename then return filename end

        local okGetPhoto, photoFromGetPhoto = pcall(function()
            return rendition:getPhoto()
        end)
        filename = okGetPhoto and getFilenameFromPhoto(photoFromGetPhoto) or nil
        if filename then return filename end
    end

    if fallbackPhotos and fallbackPhotos[index] then
        filename = getFilenameFromPhoto(fallbackPhotos[index])
        if filename then return filename end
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

local function buildOutputFilename(firstOriginalFilename, firstSourcePath, stamp)
    -- Final output name must come from the original Lightroom photo, not from Lightroom's temporary export name.
    -- Lightroom may export temporary files as 1000.tif, 1001.tif, etc. for FFmpeg; those names are intentionally ignored here.
    local sourceName = firstOriginalFilename

    if isBlank(sourceName) and firstSourcePath then
        sourceName = LrPathUtils.leafName(firstSourcePath)
    end

    if isBlank(sourceName) then
        sourceName = 'stacked_image'
    end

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
    if propertyTable.deleteTemporaryFiles == nil then propertyTable.deleteTemporaryFiles = true end
    if propertyTable.overwriteOutput == nil then propertyTable.overwriteOutput = true end
end

function exportServiceProvider.sectionsForBottomOfDialog(f, propertyTable)
    return {
        {
            title = 'Image Stacker',
            synopsis = 'Photoshop Lighten stack with FFmpeg',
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
                f:static_text {
                    title = 'Stack mode: FFmpeg Photoshop Lighten. This keeps the brightest pixel contribution instead of averaging frames. Enfuse has been removed.',
                    width_in_chars = 90,
                    height_in_lines = 2,
                },
            },
            f:row {
                f:checkbox { title = 'Overwrite existing stacked TIFF', value = bind 'overwriteOutput' },
                f:checkbox { title = 'Delete temporary files after success', value = bind 'deleteTemporaryFiles' },
            },
            f:row {
                f:static_text {
                    title = "The plugin copies rendered TIFFs to its own input_00001.tif sequence for FFmpeg. The final stack name is taken from the first original Lightroom photo, not from the temporary export filename.",
                    width_in_chars = 90,
                    height_in_lines = 2,
                },
            },
            f:row {
                f:static_text {
                    title = 'Leave FFmpeg as ffmpeg if it is available in PATH, or browse to ffmpeg.exe. Hugin is only needed when alignment is enabled. If Hugin is missing, install with: ' .. WINGET_COMMAND,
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
        '\n\nIf this is FFmpeg, install FFmpeg and restart Lightroom Classic, or browse to ffmpeg.exe in this export dialog.' ..
        '\n\nIf this is Hugin alignment, install Hugin command-line tools with:\n\n' .. WINGET_COMMAND
    LrDialogs.message('Image Stacker tool missing', message, 'critical')
    error(label .. ' is not installed or was not found.')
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

local function buildLightenFilter(inputCount)
    if inputCount < 2 then
        error('Lighten stack needs at least two inputs.')
    end

    local parts = {}
    parts[#parts + 1] = '[0:v][1:v]blend=all_mode=lighten[tmp1]'

    for index = 3, inputCount do
        local previousLabel = '[tmp' .. tostring(index - 2) .. ']'
        local inputLabel = '[' .. tostring(index - 1) .. ':v]'
        local outputLabel = '[tmp' .. tostring(index - 1) .. ']'
        parts[#parts + 1] = previousLabel .. inputLabel .. 'blend=all_mode=lighten' .. outputLabel
    end

    local lastTemp = '[tmp' .. tostring(inputCount - 1) .. ']'
    parts[#parts + 1] = lastTemp .. 'format=rgb48le[out]'

    return table.concat(parts, ';')
end

local function buildLightenBlendCommand(ffmpegToolPath, inputPaths, outputPath)
    if #inputPaths < 2 then
        error('Lighten blend command needs at least two inputs.')
    end

    local inputs = {}
    for _, path in ipairs(inputPaths) do
        inputs[#inputs + 1] = ' -i ' .. quote(path)
    end

    local filter = buildLightenFilter(#inputPaths)

    return quote(ffmpegToolPath) ..
        ' -hide_banner -y' ..
        table.concat(inputs, '') ..
        ' -filter_complex ' .. quote(filter) ..
        ' -map ' .. quote('[out]') ..
        ' -frames:v 1 ' .. quote(outputPath)
end

local function writeLightenStackBatch(p)
    local logPath = LrPathUtils.child(p.workDir, 'ffmpeg_lighten_stack.log')
    local exitPath = LrPathUtils.child(p.workDir, 'lighten_exit_code.txt')
    local batPath = LrPathUtils.child(p.workDir, 'run_ffmpeg_lighten_stack.bat')
    local partialDir = LrPathUtils.child(p.workDir, 'ffmpeg_lighten_partials')
    local outputCheck = ''

    ensureDirectory(partialDir)

    local existingPartials = LrFileUtils.files(partialDir)
    if existingPartials then
        for path in existingPartials do
            deleteFileSafely(path)
        end
    end

    if not p.overwriteOutput then
        outputCheck = 'if exist "%OUTPUT%" (\r\n  echo ERROR: Output already exists and overwrite is disabled. >> "%LOG%"\r\n  > "%EXITFILE%" echo 10\r\n  exit /b 10\r\n)'
    else
        outputCheck = 'if exist "%OUTPUT%" del /q "%OUTPUT%" >> "%LOG%" 2>&1'
    end

    local frameCount = tonumber(p.frameCount) or #p.inputPaths
    local lines = {
        '@echo off',
        'setlocal',
        'set "LOG=' .. logPath .. '"',
        'set "EXITFILE=' .. exitPath .. '"',
        'set "OUTPUT=' .. p.outputPath .. '"',
        'if exist "%EXITFILE%" del /q "%EXITFILE%" >nul 2>&1',
        'echo ===== Lightroom Image Stacker FFmpeg Photoshop Lighten Stack ===== > "%LOG%"',
        'echo Date: %DATE% %TIME% >> "%LOG%"',
        'echo Working directory: ' .. p.workDir .. ' >> "%LOG%"',
        'echo Output: %OUTPUT% >> "%LOG%"',
        'echo Frame count: ' .. tostring(frameCount) .. ' >> "%LOG%"',
        'echo Mode: blend=all_mode=lighten >> "%LOG%"',
        'echo Chunk size: ' .. tostring(LIGHTEN_CHUNK_SIZE) .. ' >> "%LOG%"',
        'echo. >> "%LOG%"',
        outputCheck,
    }

    local currentInputs = p.inputPaths
    local pass = 1

    while #currentInputs > 1 do
        local nextInputs = {}
        local chunkIndex = 1
        local index = 1

        while index <= #currentInputs do
            local chunk = {}
            local lastIndex = math.min(index + LIGHTEN_CHUNK_SIZE - 1, #currentInputs)

            for i = index, lastIndex do
                chunk[#chunk + 1] = currentInputs[i]
            end

            if #chunk == 1 then
                nextInputs[#nextInputs + 1] = chunk[1]
            else
                local partialOutput = LrPathUtils.child(
                    partialDir,
                    string.format('lighten_pass_%02d_chunk_%05d.tif', pass, chunkIndex)
                )
                local command = buildLightenBlendCommand(p.ffmpegToolPath, chunk, partialOutput)
                local batchCommand = command:gsub('%%', '%%%%')

                lines[#lines + 1] = 'echo Pass ' .. tostring(pass) .. ', chunk ' .. tostring(chunkIndex) .. ', inputs ' .. tostring(#chunk) .. ' >> "%LOG%"'
                lines[#lines + 1] = batchCommand .. ' >> "%LOG%" 2>&1'
                lines[#lines + 1] = 'set "LIGHTEN_EXIT=%ERRORLEVEL%"'
                lines[#lines + 1] = 'if not "%LIGHTEN_EXIT%"=="0" ('
                lines[#lines + 1] = '  echo ERROR: FFmpeg Lighten stack failed. Exit code: %LIGHTEN_EXIT% >> "%LOG%"'
                lines[#lines + 1] = '  > "%EXITFILE%" echo %LIGHTEN_EXIT%'
                lines[#lines + 1] = '  exit /b %LIGHTEN_EXIT%'
                lines[#lines + 1] = ')'
                lines[#lines + 1] = 'if not exist ' .. quote(partialOutput) .. ' ('
                lines[#lines + 1] = '  echo ERROR: Partial output was not created: ' .. partialOutput .. ' >> "%LOG%"'
                lines[#lines + 1] = '  > "%EXITFILE%" echo 2'
                lines[#lines + 1] = '  exit /b 2'
                lines[#lines + 1] = ')'

                nextInputs[#nextInputs + 1] = partialOutput
            end

            index = index + LIGHTEN_CHUNK_SIZE
            chunkIndex = chunkIndex + 1
        end

        currentInputs = nextInputs
        pass = pass + 1
    end

    lines[#lines + 1] = 'copy /Y ' .. quote(currentInputs[1]) .. ' "%OUTPUT%" >> "%LOG%" 2>&1'
    lines[#lines + 1] = 'set "COPY_EXIT=%ERRORLEVEL%"'
    lines[#lines + 1] = 'if not "%COPY_EXIT%"=="0" ('
    lines[#lines + 1] = '  echo ERROR: Could not copy final Lighten stack to output. Exit code: %COPY_EXIT% >> "%LOG%"'
    lines[#lines + 1] = '  > "%EXITFILE%" echo %COPY_EXIT%'
    lines[#lines + 1] = '  exit /b %COPY_EXIT%'
    lines[#lines + 1] = ')'
    lines[#lines + 1] = 'if not exist "%OUTPUT%" ('
    lines[#lines + 1] = '  echo ERROR: FFmpeg returned success but output file was not found. >> "%LOG%"'
    lines[#lines + 1] = '  > "%EXITFILE%" echo 2'
    lines[#lines + 1] = '  exit /b 2'
    lines[#lines + 1] = ')'
    lines[#lines + 1] = 'for %%A in ("%OUTPUT%") do if %%~zA LSS 1 ('
    lines[#lines + 1] = '  echo ERROR: Output file exists but is empty. >> "%LOG%"'
    lines[#lines + 1] = '  > "%EXITFILE%" echo 3'
    lines[#lines + 1] = '  exit /b 3'
    lines[#lines + 1] = ')'
    lines[#lines + 1] = 'for %%A in ("%OUTPUT%") do echo Output size: %%~zA bytes >> "%LOG%"'
    lines[#lines + 1] = '> "%EXITFILE%" echo 0'
    lines[#lines + 1] = 'exit /b 0'

    writeTextFile(batPath, table.concat(lines, '\r\n'))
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
    local alignToolPath = resolveToolPath(propertyTable.alignToolPath, propertyTable.huginBinPath, ALIGN_TOOL_NAME, 'align_image_stack')
    local ffmpegToolPath = isBlank(propertyTable.ffmpegToolPath) and 'ffmpeg' or tostring(propertyTable.ffmpegToolPath)
    local stamp = isBlank(propertyTable.stackRunStamp) and timestamp() or tostring(propertyTable.stackRunStamp)

    requireTool(ffmpegToolPath, 'FFmpeg stacking tool')
    if propertyTable.runAlignment then
        requireTool(alignToolPath, 'Alignment tool align_image_stack')
    end

    local progressScope = exportContext:configureProgress {
        title = 'Image Stacker Export',
        renderPortion = 0.60,
    }

    local fallbackPhotos = collectFallbackPhotos(exportContext)
    local fallbackFirstFilename = getPhotoFilename(nil, fallbackPhotos, 1)
    local fallbackFirstPath = getPhotoPath(nil, fallbackPhotos, 1)

    local workFiles = {}
    local sourceRenderedFiles = {}
    local completed = 0
    local total = exportContext.exportSession:countRenditions()
    local actualExportFolder = nil
    local sourceFolder = nil
    local firstSourcePath = fallbackFirstPath
    local firstOriginalFilename = fallbackFirstFilename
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
        local sourceFilename = getPhotoFilename(rendition, fallbackPhotos, completed + 1)

        if completed == 0 then
            if isBlank(firstSourcePath) then firstSourcePath = sourcePath end
            if isBlank(firstOriginalFilename) then firstOriginalFilename = sourceFilename end
        end

        local success, renderedPathOrMessage = rendition:waitForRender()
        if not success then
            error('Lightroom render failed: ' .. tostring(renderedPathOrMessage))
        end

        local renderedPath = normalizePath(renderedPathOrMessage)
        local renderedFolder = normalizePath(LrPathUtils.parent(renderedPath))

        if not actualExportFolder then
            actualExportFolder = renderedFolder
            firstRenderedPath = renderedPath
            if isBlank(firstSourcePath) then firstSourcePath = sourcePath end
            if isBlank(firstOriginalFilename) then firstOriginalFilename = sourceFilename end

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
            outputPath = LrPathUtils.child(sourceFolder, buildOutputFilename(firstOriginalFilename, firstSourcePath, stamp))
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
        'First original Lightroom filename used for output name:\n' .. tostring(firstOriginalFilename or '') .. '\n\n' ..
        'Fallback first filename from catalog/export session:\n' .. tostring(fallbackFirstFilename or '') .. '\n\n' ..
        'First original Lightroom source path, if available:\n' .. tostring(firstSourcePath or '') .. '\n\n' ..
        'Fallback first path from catalog/export session:\n' .. tostring(fallbackFirstPath or '') .. '\n\n' ..
        'Filename lookup diagnostics:\n' .. table.concat(filenameLookupDiagnostics, '\n') .. '\n\n' ..
        'First rendered temporary file from Lightroom:\n' .. tostring(firstRenderedPath) .. '\n\n' ..
        'Source/output folder:\n' .. tostring(sourceFolder) .. '\n\n' ..
        'Lightroom stack_temp render folder:\n' .. tostring(actualExportFolder) .. '\n\n' ..
        'Stale/nominal Lightroom property LR_export_destinationPathPrefix:\n' .. tostring(propertyTable.LR_export_destinationPathPrefix or '') .. '\n\n' ..
        'Run alignment:\n' .. tostring(propertyTable.runAlignment) .. '\n\n' ..
        'Configured Hugin bin folder:\n' .. tostring(propertyTable.huginBinPath or '') .. '\n\n' ..
        'Configured alignment tool override:\n' .. tostring(propertyTable.alignToolPath or '') .. '\n\n' ..
        'Resolved alignment tool:\n' .. tostring(alignToolPath or '') .. '\n\n' ..
        'Resolved ffmpeg tool:\n' .. tostring(ffmpegToolPath or '') .. '\n\n' ..
        'Stack mode:\nFFmpeg Photoshop Lighten blend\n\n' ..
        'Lighten chunk size:\n' .. tostring(LIGHTEN_CHUNK_SIZE) .. '\n\n' ..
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

    progressScope:setCaption('Starting FFmpeg Photoshop Lighten stack...')
    progressScope:setPortionComplete(78, 100)

    local stackCommand, stackLogPath, stackBatPath, stackExitPath = writeLightenStackBatch {
        ffmpegToolPath = ffmpegToolPath,
        workDir = workDir,
        inputPaths = stackInputs,
        frameCount = #stackInputs,
        outputPath = outputPath,
        overwriteOutput = propertyTable.overwriteOutput,
    }

    local stackScope = LrProgressScope {
        title = 'Image Stacker FFmpeg Lighten',
        functionContext = functionContext,
    }
    stackScope:setCaption('FFmpeg is Lighten-blending the stacked TIFF...')

    local stackLaunchExitCode = LrTasks.execute(stackCommand)
    if stackLaunchExitCode ~= 0 then
        finishProgressScope(stackScope)
        LrDialogs.message('Stacking launch failed', 'Could not start FFmpeg.\n\nLaunch exit code: ' .. tostring(stackLaunchExitCode) .. '\n\nLog file:\n' .. stackLogPath .. '\n\nBatch file:\n' .. stackBatPath, 'critical')
        error('Stacking launch failed. See log: ' .. stackLogPath)
    end

    local stackExitCode = waitForExit(stackExitPath, stackScope, 'FFmpeg is Lighten-blending', progressScope)
    finishProgressScope(stackScope)
    if stackExitCode ~= 0 then
        LrDialogs.message('Stacking failed', 'Exit code: ' .. tostring(stackExitCode) .. '\n\nTemporary files were kept.\n\nLog file:\n' .. stackLogPath .. '\n\nBatch file:\n' .. stackBatPath, 'critical')
        error('Stacking failed. See log: ' .. stackLogPath)
    end

    if not LrFileUtils.exists(outputPath) then
        LrDialogs.message('Stacked image missing', 'FFmpeg returned success, but the output TIFF was not found.\n\nExpected output:\n' .. outputPath .. '\n\nLog file:\n' .. stackLogPath, 'critical')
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
    --else
       --LrDialogs.message('Image stack complete', 'Created and imported:\n' .. outputPath, 'info')
    end
end

return exportServiceProvider
