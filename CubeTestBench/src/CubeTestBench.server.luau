-- CubeTestBench v4: try Cube mesh prompts without uploading, then save the ones you
-- pick to your account as finished, reusable Models.
local RunService = game:GetService("RunService")
if not plugin or not RunService:IsEdit() then
	return
end

local AssetService = game:GetService("AssetService")
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local GenerationService = game:GetService("GenerationService")
local Selection = game:GetService("Selection")

local TESTS_FOLDER = "CubeTests"
local KEPT_FOLDER = "CubeKept"
local GAP = 4
local MIN_TRIANGLES, MAX_TRIANGLES = 100, 20000
local MIN_SIZE, MAX_SIZE = 1, 500
local CONFIRM_SECONDS = 8
-- Roblox draws a Model's icon right after upload. If the texture is only seconds
-- old the icon comes out grey, so wait this long between the two.
local ICON_WAIT_SECONDS = 60

---------------------------------------------------------------- toolbar + window
local toolbar = plugin:CreateToolbar("Cube Test Bench")
local toggleButton = toolbar:CreateButton("CubeTestBenchToggle", "Show or hide the Cube Test Bench", "", "Cube Test Bench")
toggleButton.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Left, false, false, 300, 460, 240, 340)
local widget = plugin:CreateDockWidgetPluginGuiAsync("CubeTestBenchWidget", widgetInfo)
widget.Name = "CubeTestBenchWidget"
widget.Title = "Cube Test Bench"

---------------------------------------------------------------- theming
local themed = {}
local function applyTheme(instance, property, color)
	table.insert(themed, { instance, property, color })
	instance[property] = settings().Studio.Theme:GetColor(color)
end
local themeConnection = settings().Studio.ThemeChanged:Connect(function()
	for _, entry in themed do
		entry[1][entry[2]] = settings().Studio.Theme:GetColor(entry[3])
	end
end)

local Style = Enum.StudioStyleGuideColor

---------------------------------------------------------------- ui
local page = Instance.new("ScrollingFrame")
page.Name = "Page"
page.Size = UDim2.fromScale(1, 1)
page.CanvasSize = UDim2.new()
page.AutomaticCanvasSize = Enum.AutomaticSize.Y
page.ScrollingDirection = Enum.ScrollingDirection.Y
page.ScrollBarThickness = 6
page.BorderSizePixel = 0
applyTheme(page, "BackgroundColor3", Style.MainBackground)
page.Parent = widget

local padding = Instance.new("UIPadding")
padding.PaddingTop = UDim.new(0, 12)
padding.PaddingBottom = UDim.new(0, 12)
padding.PaddingLeft = UDim.new(0, 12)
padding.PaddingRight = UDim.new(0, 12)
padding.Parent = page

local layout = Instance.new("UIListLayout")
layout.Padding = UDim.new(0, 6)
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Parent = page

local order = 0
local function nextOrder()
	order += 1
	return order
end

local function makeLabel(name, text, height, color)
	local label = Instance.new("TextLabel")
	label.Name = name
	label.BackgroundTransparency = 1
	label.Size = UDim2.new(1, 0, 0, height or 18)
	label.Font = Enum.Font.SourceSans
	label.TextSize = 16
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.TextWrapped = true
	label.Text = text
	label.LayoutOrder = nextOrder()
	applyTheme(label, "TextColor3", color or Style.MainText)
	label.Parent = page
	return label
end

local function makeBox(name, text, placeholder, height)
	local box = Instance.new("TextBox")
	box.Name = name
	box.Size = UDim2.new(1, 0, 0, height or 28)
	box.Font = Enum.Font.SourceSans
	box.TextSize = 16
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.TextWrapped = true
	box.ClearTextOnFocus = false
	box.Text = text
	box.PlaceholderText = placeholder
	box.LayoutOrder = nextOrder()
	applyTheme(box, "BackgroundColor3", Style.InputFieldBackground)
	applyTheme(box, "BorderColor3", Style.InputFieldBorder)
	applyTheme(box, "TextColor3", Style.MainText)
	applyTheme(box, "PlaceholderColor3", Style.DimmedText)
	local inner = Instance.new("UIPadding")
	inner.PaddingLeft = UDim.new(0, 8)
	inner.PaddingRight = UDim.new(0, 8)
	inner.PaddingTop = UDim.new(0, 4)
	inner.PaddingBottom = UDim.new(0, 4)
	inner.Parent = box
	box.Parent = page
	return box
end

local function makeButton(name, text, height, background, foreground)
	local button = Instance.new("TextButton")
	button.Name = name
	button.Size = UDim2.new(1, 0, 0, height)
	button.Font = Enum.Font.SourceSansSemibold
	button.TextSize = 16
	button.Text = text
	button.BorderSizePixel = 0
	button.LayoutOrder = nextOrder()
	applyTheme(button, "BackgroundColor3", background)
	applyTheme(button, "TextColor3", foreground)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 4)
	corner.Parent = button
	button.Parent = page
	return button
end

local KEEP_TEXT = "Keep selected"

makeLabel("PromptLabel", "Prompt")
local promptBox = makeBox("PromptBox", plugin:GetSetting("prompt") or "", "a weathered stone well", 56)
promptBox.TextYAlignment = Enum.TextYAlignment.Top
makeLabel("TrianglesLabel", "Max triangles")
local trianglesBox = makeBox("TrianglesBox", tostring(plugin:GetSetting("triangles") or 2000), "2000")
makeLabel("SizeLabel", "Longest side (studs)")
local sizeBox = makeBox("SizeBox", tostring(plugin:GetSetting("size") or 8), "8")
local generateButton = makeButton("GenerateButton", "Generate", 34, Style.DialogMainButton, Style.DialogMainButtonText)
local keepButton = makeButton("KeepButton", KEEP_TEXT, 28, Style.DialogButton, Style.DialogButtonText)
local clearButton = makeButton("ClearButton", "Clear all tests", 28, Style.DialogButton, Style.DialogButtonText)
makeLabel("NoteLabel", "Tests disappear when you close Studio. Keep the ones you like first.", 36, Style.DimmedText)
local statusLabel = makeLabel("StatusLabel", "Ready. Nothing is uploaded until you keep it.", 60)
statusLabel.AutomaticSize = Enum.AutomaticSize.Y

---------------------------------------------------------------- helpers
local function readNumber(box, low, high, fallback)
	local value = tonumber(box.Text)
	if not value or value ~= value then
		value = fallback
	end
	value = math.clamp(value, low, high)
	box.Text = tostring(value)
	return value
end

local function getFolder(name)
	local folder = workspace:FindFirstChild(name)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = name
		folder.Parent = workspace
	end
	return folder
end

local function getMeshParts(model)
	local parts = {}
	for _, part in model:GetDescendants() do
		if part:IsA("MeshPart") then
			table.insert(parts, part)
		end
	end
	return parts
end

-- Returns nil when the mesh data is gone, which is what happens after Studio closes.
local function countTriangles(model)
	local total = 0
	for _, part in getMeshParts(model) do
		local ok, mesh = pcall(function()
			return AssetService:CreateEditableMeshAsync(part.MeshContent)
		end)
		if not ok or not mesh then
			return nil
		end
		total += #mesh:GetFaces()
		mesh:Destroy()
	end
	return total
end

-- The first model goes in front of the camera, resting on whatever is below it.
-- Later ones line up beside the newest one so they can be compared.
local function placeModel(model)
	local halfSize = model:GetExtentsSize() / 2
	local previous, latest = nil, -1
	for _, name in { TESTS_FOLDER, KEPT_FOLDER } do
		local folder = workspace:FindFirstChild(name)
		for _, child in folder and folder:GetChildren() or {} do
			local index = child:GetAttribute("TestIndex")
			if child:IsA("Model") and index and index > latest then
				previous, latest = child, index
			end
		end
	end

	local target
	if previous then
		local box = previous:GetBoundingBox()
		local half = previous:GetExtentsSize() / 2
		target = Vector3.new(box.Position.X + half.X + GAP + halfSize.X, box.Position.Y - half.Y + halfSize.Y, box.Position.Z)
	else
		local camera = workspace.CurrentCamera.CFrame
		target = camera.Position + camera.LookVector * 25
		local hit = workspace:Raycast(target + Vector3.new(0, 50, 0), Vector3.new(0, -500, 0))
		if hit then
			target = Vector3.new(target.X, hit.Position.Y + halfSize.Y, target.Z)
		end
	end

	local center = model:GetBoundingBox().Position
	model:PivotTo(model:GetPivot() + (target - center))
	model:SetAttribute("TestIndex", latest + 1)
end

---------------------------------------------------------------- generate
local busy = false

local function generate()
	if busy then
		return
	end
	local prompt = string.match(promptBox.Text, "^%s*(.-)%s*$")
	if prompt == "" then
		statusLabel.Text = "Type a prompt first."
		return
	end
	local triangles = math.floor(readNumber(trianglesBox, MIN_TRIANGLES, MAX_TRIANGLES, 2000))
	trianglesBox.Text = tostring(triangles)
	local size = readNumber(sizeBox, MIN_SIZE, MAX_SIZE, 8)
	plugin:SetSetting("prompt", prompt)
	plugin:SetSetting("triangles", triangles)
	plugin:SetSetting("size", size)

	busy = true
	local generating = true
	generateButton.Text = "Generating..."
	local started = os.clock()
	task.spawn(function()
		while generating do
			statusLabel.Text = string.format("Generating... %d s (usually about 20)", math.floor(os.clock() - started))
			task.wait(1)
		end
	end)

	local ok, result = pcall(function()
		return (GenerationService:GenerateModelAsync(
			{ TextPrompt = prompt, MaxTriangles = triangles },
			{ PredefinedSchema = "Body1" }
		))
	end)
	local seconds = os.clock() - started

	local message
	if ok then
		local model = result
		local recording = ChangeHistoryService:TryBeginRecording("Cube test: " .. prompt)
		local placed, problem = pcall(function()
			for _, part in model:GetDescendants() do
				if part:IsA("BasePart") then
					part.Anchored = true
				end
			end
			local extents = model:GetExtentsSize()
			model:ScaleTo(model:GetScale() * size / math.max(extents.X, extents.Y, extents.Z))
			model.Name = prompt
			model:SetAttribute("Prompt", prompt)
			model:SetAttribute("MaxTriangles", triangles)
			placeModel(model)
			model.Parent = getFolder(TESTS_FOLDER)
			Selection:Set({ model })
		end)
		if recording then
			ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
		end
		if placed then
			local actual = countTriangles(model)
			message = string.format("Done in %.0f s. %s triangles.\nClick in the 3D view and press F to frame it.", seconds, actual and tostring(actual) or "Unknown")
		else
			message = "Generated, but couldn't place it: " .. tostring(problem)
		end
	else
		message = "Generation failed: " .. tostring(result)
	end

	generating = false
	busy = false
	generateButton.Text = "Generate"
	statusLabel.Text = message
end

---------------------------------------------------------------- uploads (permanent)
-- With updateTarget, publishes a new version of that asset instead of a new asset.
local function uploadOnce(object, assetType, name, updateTarget)
	local options
	if updateTarget then
		options = { UpdateTarget = updateTarget }
	else
		options = { Name = name, Description = "Generated with Cube Test Bench" }
		if assetType == Enum.AssetType.Model then
			options.IsPackage = false
		end
	end
	return AssetService:CreatePlatformContentAsync(object, assetType, options)
end

local function explainUploadError(err)
	if typeof(err) ~= "table" then
		return tostring(err)
	end
	if err.Code == "NotAllowed" and err.Reason == "SettingOff" then
		return "Studio is blocking uploads from local plugins. Turn on Allow Local Plugins To Create Assets in Studio's settings, then try again."
	elseif err.Code == "ContentRejected" then
		return "Roblox rejected it during its checks: " .. tostring(err.Message)
	elseif err.Code == "UploadFailed" and not err.Retryable then
		return "The upload may or may not have gone through. Check your Creations before trying again. " .. tostring(err.Message)
	end
	return tostring(err.Code) .. ": " .. tostring(err.Message)
end

-- Returns the address of the asset, or nil and a reason.
local function upload(object, assetType, name, updateTarget)
	local lastError
	for _ = 1, 3 do
		local ok, result = pcall(uploadOnce, object, assetType, name, updateTarget)
		if ok then
			return result.Uri
		end
		lastError = result
		if typeof(result) ~= "table" then
			break
		elseif result.Code == "RateLimited" then
			statusLabel.Text = "Roblox's upload limit was reached. Waiting to try again..."
			task.wait(math.clamp(result.RetryAfter or 60, 1, 60))
		elseif result.Code == "UploadFailed" and result.Retryable then
			task.wait(5)
		else
			break
		end
	end
	return nil, explainUploadError(lastError)
end

local function assetName(text)
	local cut = utf8.offset(text, 41)
	return cut and string.sub(text, 1, cut - 1) or text
end

-- When each model's texture was uploaded, so the Model upload knows how long to wait.
local textureUploadedAt = {}

-- Uploads one part's mesh and texture. Finished uploads are remembered on the
-- part, so trying again never uploads the same thing twice.
local function uploadPart(model, part, name)
	if not part:GetAttribute("MeshAsset") then
		statusLabel.Text = "Uploading the mesh..."
		local mesh = AssetService:CreateEditableMeshAsync(part.MeshContent)
		if not mesh then
			return false, "Not enough memory to read the mesh."
		end
		local uri, problem = upload(mesh, Enum.AssetType.Mesh, name)
		mesh:Destroy()
		if not uri then
			return false, problem
		end
		part:SetAttribute("MeshAsset", uri)
	end
	if part.TextureContent.SourceType ~= Enum.ContentSourceType.None and not part:GetAttribute("ImageAsset") then
		statusLabel.Text = "Uploading the texture..."
		local image = AssetService:CreateEditableImageAsync(part.TextureContent)
		if not image then
			return false, "Not enough memory to read the texture."
		end
		local uri, problem = upload(image, Enum.AssetType.Image, name .. " texture")
		image:Destroy()
		if not uri then
			return false, problem
		end
		part:SetAttribute("ImageAsset", uri)
		textureUploadedAt[model] = os.clock()
	end
	return true
end

-- Builds a copy of a part that points at uploaded assets.
local function buildSavedPart(part, meshContent, imageContent)
	local saved = AssetService:CreateMeshPartAsync(meshContent, {
		CollisionFidelity = part.CollisionFidelity,
		RenderFidelity = part.RenderFidelity,
	})
	saved.Name = part.Name
	if imageContent then
		saved.TextureContent = imageContent
	end
	saved.Color = part.Color
	saved.Material = part.Material
	saved.Anchored = part.Anchored
	saved.CanCollide = part.CanCollide
	saved.Size = part.Size
	saved.PivotOffset = part.PivotOffset
	saved.CFrame = part.CFrame
	for key, value in part:GetAttributes() do
		saved:SetAttribute(key, value)
	end
	return saved
end

-- Swaps a test's temporary parts for saved ones and moves it to the kept folder.
-- Returns false if Roblox can't load the new uploads yet.
local function swapInSavedParts(model)
	local replacements = {}
	for _, part in getMeshParts(model) do
		local image = part:GetAttribute("ImageAsset")
		local built, saved = pcall(buildSavedPart, part, Content.fromUri(part:GetAttribute("MeshAsset")), image and Content.fromUri(image))
		if not built then
			return false
		end
		table.insert(replacements, { part, saved })
	end

	local recording = ChangeHistoryService:TryBeginRecording("Keep Cube test: " .. model.Name)
	for _, pair in replacements do
		local old, new = pair[1], pair[2]
		local parent = old.Parent
		if parent:IsA("Model") and parent.PrimaryPart == old then
			parent.PrimaryPart = nil
			new.Parent = parent
			parent.PrimaryPart = new
		else
			new.Parent = parent
		end
		old.Parent = nil
	end
	model.Parent = getFolder(KEPT_FOLDER)
	Selection:Set({ model })
	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end
	return true
end

-- Saves the finished object, with its size and texture, as one reusable Model.
-- If it already has a Model, publishes a new version, which redraws the icon.
local function uploadModel(model)
	local existing = model:GetAttribute("ModelAsset")
	local uploadedAt = textureUploadedAt[model]
	while uploadedAt and os.clock() - uploadedAt < ICON_WAIT_SECONDS do
		statusLabel.Text = string.format("Mesh and texture saved. Waiting %d s so the icon gets its texture...", math.ceil(ICON_WAIT_SECONDS - (os.clock() - uploadedAt)))
		task.wait(1)
	end
	statusLabel.Text = existing and "Refreshing the icon..." or "Uploading the finished Model..."
	local copy = model:Clone()
	copy:SetAttribute("TestIndex", nil)
	copy:SetAttribute("ModelAsset", nil)
	local target = existing and string.match(existing, "^rbxassetid://%d+")
	local uri, problem = upload(copy, Enum.AssetType.Model, assetName(model.Name), target)
	copy:Destroy()
	if not uri then
		return false, problem
	end
	model:SetAttribute("ModelAsset", uri)
	textureUploadedAt[model] = nil
	return true
end

---------------------------------------------------------------- keep
-- Lists what keeping this model would still add to the account.
local function getPendingUploads(model)
	local meshes, images = 0, 0
	for _, part in getMeshParts(model) do
		if not part:GetAttribute("MeshAsset") then
			meshes += 1
		end
		if part.TextureContent.SourceType ~= Enum.ContentSourceType.None and not part:GetAttribute("ImageAsset") then
			images += 1
		end
	end
	local pending = {}
	for _, entry in { { meshes, "Mesh" }, { images, "Image" }, { model:GetAttribute("ModelAsset") and 0 or 1, "Model" } } do
		if entry[1] > 0 then
			table.insert(pending, entry[1] .. " " .. entry[2])
		end
	end
	return pending
end

local function getSelectedModel()
	local found = nil
	for _, name in { TESTS_FOLDER, KEPT_FOLDER } do
		local folder = workspace:FindFirstChild(name)
		for _, instance in folder and Selection:Get() or {} do
			if instance:IsDescendantOf(folder) then
				local model = instance
				while model.Parent ~= folder do
					model = model.Parent
				end
				if found and found ~= model then
					return nil, "Select just one model at a time."
				end
				found = model
			end
		end
	end
	if found then
		return found
	end
	return nil, "Select a test in the 3D view or Explorer first."
end

-- Inserting from the Toolbox can drop a model inside the selected one.
local function findNestedModel(model)
	for _, child in model:GetDescendants() do
		if child:IsA("Model") and child:GetAttribute("Prompt") then
			return child
		end
	end
	return nil
end

local confirmModel, confirmToken = nil, 0

local function resetConfirm()
	confirmModel = nil
	confirmToken += 1
	keepButton.Text = KEEP_TEXT
end

local function keep()
	if busy then
		return
	end
	local model, problem = getSelectedModel()
	if not model then
		resetConfirm()
		statusLabel.Text = problem
		return
	end
	if #getMeshParts(model) == 0 or not countTriangles(model) then
		resetConfirm()
		statusLabel.Text = "This test's mesh is gone, probably because Studio was closed. Generate it again."
		return
	end
	local nested = findNestedModel(model)
	if nested then
		resetConfirm()
		statusLabel.Text = string.format("Another model, \"%s\", is inside this one. Move or delete it in Explorer first, or both would be saved together.", nested.Name)
		return
	end

	local refreshing = model:GetAttribute("ModelAsset") ~= nil
	if confirmModel ~= model then
		resetConfirm()
		confirmModel = model
		local token = confirmToken
		if refreshing then
			keepButton.Text = "Click again to refresh its icon"
			statusLabel.Text = string.format("\"%s\" is already kept. If its icon is grey, refreshing saves a new version of the same Model. It adds nothing to your Creations.", model.Name)
		else
			keepButton.Text = "Click again to upload permanently"
			statusLabel.Text = string.format("Keeping \"%s\" adds these to your Roblox account: %s. They can't be archived afterward.", model.Name, table.concat(getPendingUploads(model), ", "))
		end
		task.delay(CONFIRM_SECONDS, function()
			if confirmToken == token then
				resetConfirm()
				statusLabel.Text = "Nothing was uploaded."
			end
		end)
		return
	end

	resetConfirm()
	busy = true
	keepButton.Text = "Uploading..."

	local message
	local ok, err = pcall(function()
		local kept = workspace:FindFirstChild(KEPT_FOLDER)
		if not (kept and model:IsDescendantOf(kept)) then
			for _, part in getMeshParts(model) do
				local uploaded, reason = uploadPart(model, part, assetName(model.Name))
				if not uploaded then
					message = "Not kept yet. " .. reason
					return
				end
			end
			if not swapInSavedParts(model) then
				message = "The mesh is uploaded, but Roblox isn't ready to load it yet. Click Keep selected again in a minute. It won't upload twice."
				return
			end
		end

		local uploaded, reason = uploadModel(model)
		if not uploaded then
			if refreshing then
				message = "The icon wasn't refreshed. " .. reason
			else
				message = "The mesh and texture are saved, but the finished Model isn't. " .. reason .. " Click Keep selected to try that last step again."
			end
			return
		end
		-- Deselect, so the next Toolbox insert doesn't land inside this model.
		Selection:Set({})
		if refreshing then
			message = "Saved a new version. The icon can take a few minutes to update."
		else
			message = string.format("Kept. To reuse it anywhere, insert the Model named \"%s\" from your Toolbox. It's also in the %s folder here, so save your place.", assetName(model.Name), KEPT_FOLDER)
		end
	end)
	if not ok then
		message = "Something went wrong: " .. tostring(err)
	end

	busy = false
	keepButton.Text = KEEP_TEXT
	statusLabel.Text = message
end

---------------------------------------------------------------- clear
local function clearTests()
	if busy then
		statusLabel.Text = "Wait for the current job to finish."
		return
	end
	resetConfirm()
	local folder = workspace:FindFirstChild(TESTS_FOLDER)
	if not folder then
		statusLabel.Text = "No tests to clear."
		return
	end
	local count = #folder:GetChildren()
	local recording = ChangeHistoryService:TryBeginRecording("Clear Cube tests")
	folder.Parent = nil
	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end
	statusLabel.Text = string.format("Cleared %d test%s. Undo brings them back.", count, count == 1 and "" or "s")
end

generateButton.Activated:Connect(generate)
keepButton.Activated:Connect(keep)
clearButton.Activated:Connect(clearTests)
toggleButton.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	toggleButton:SetActive(widget.Enabled)
end)
toggleButton:SetActive(widget.Enabled)

plugin.Unloading:Connect(function()
	busy = false
	confirmToken += 1
	themeConnection:Disconnect()
end)

-- Point out empty leftovers from an earlier Studio session.
task.spawn(function()
	local folder = workspace:FindFirstChild(TESTS_FOLDER)
	for _, child in folder and folder:GetChildren() or {} do
		if child:IsA("Model") and not countTriangles(child) then
			if not busy then
				statusLabel.Text = "Some tests from an earlier session have lost their meshes and are now invisible. Clear all tests removes them."
			end
			return
		end
	end
end)
