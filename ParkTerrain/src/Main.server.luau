-- Park terrain: a Studio plugin that grows terrain around the park's WellSite markers. It is a tool for building
-- the place, not part of the game: the terrain it makes is saved in the place like anything else built in Studio.
-- Build it into Studio's plugins folder with
--   rojo build terrain-plugin.project.json --plugin ParkTerrain.rbxm
-- It adds a "Park terrain" toolbar with a "Generate terrain" button.
--
-- What it makes: flat ground around every WellSite and SpawnLocation (and any part tagged "FlatGround"), sitting
-- just below each part's top; gentle hills between them that grow rougher further out; a ridge ringing the park
-- so its edge isn't visible; and water in the low hollows. Steep slopes turn to rock and shores to sand.
-- Settings are attributes on Workspace.Terrain (added the first time it runs): change them in the Properties
-- panel and click the button again. Each run replaces the terrain it made before, and Ctrl+Z / Cmd+Z undoes it.

local ChangeHistoryService = game:GetService("ChangeHistoryService")
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local WellSites = require((script.Parent :: Instance):WaitForChild("WellSites"))

local RES = 4 -- terrain voxels are 4 studs
-- Roblox draws the ground half a voxel above where occupancy alone puts it: a voxel spanning y0 to y0 + RES with
-- occupancy f shows its surface at y0 + RES / 2 + f * RES (measured with raycasts). Heights are lowered by this
-- before they become occupancies, so the ground ends up where it's asked to be.
local SURFACE_LIFT = RES / 2
local CHUNK = 32 -- columns per side written in one WriteVoxels call
local FLAT_TAG = "FlatGround"
local WELL_HALF = 12 -- a well's pad is about 20 studs across, so its clearing is at least 24 x 24

-- The settings and their defaults, all in studs except Seed. They live as attributes on Workspace.Terrain.
local SETTINGS: { { name: string, default: number } } = {
	{ name = "Seed", default = 1 }, -- a different number gives different hills
	{ name = "Margin", default = 320 }, -- how far the terrain reaches past the outermost flat spot
	{ name = "HillHeight", default = 24 }, -- how high and low the hills between the flat spots go
	{ name = "EdgeHeight", default = 90 }, -- the height of the ridge around the park
	{ name = "ClearingSize", default = 10 }, -- flat ground past each flat spot's edges
	{ name = "BlendDistance", default = 40 }, -- how far the flat ground takes to blend into the hills
	{ name = "GroundBelowTop", default = 0.5 }, -- how far the ground sits below each flat spot's top
	{ name = "WaterDepth", default = 8 }, -- water fills hollows this far below the lowest flat spot; 0 for none
}
-- Where the last run put terrain, so the next one clears it all even if the park has shrunk.
local LAST_MIN, LAST_MAX = "GeneratedMin", "GeneratedMax"

type Settings = { [string]: number }

-- A level patch of ground: centre, the directions of its sides, half sizes and the ground height.
type Flat = { x: number, z: number, rx: number, rz: number, fx: number, fz: number, hx: number, hz: number, ground: number }

local function readSettings(terrain: Terrain): Settings
	local s = {}
	for _, setting in SETTINGS do
		local v = terrain:GetAttribute(setting.name)
		if typeof(v) ~= "number" then
			v = setting.default
			terrain:SetAttribute(setting.name, v)
		end
		s[setting.name] = v
	end
	return s
end

local function flatSpots(s: Settings): { Flat }
	local parts: { BasePart } = {}
	local seen: { [BasePart]: boolean } = {}
	local function add(p: Instance)
		if p:IsA("BasePart") and not seen[p] then
			seen[p] = true
			table.insert(parts, p)
		end
	end
	for _, site in WellSites.all() do
		add(site)
	end
	for _, d in Workspace:GetDescendants() do
		if d:IsA("SpawnLocation") then
			add(d)
		end
	end
	for _, p in CollectionService:GetTagged(FLAT_TAG) do
		add(p)
	end

	local flats = {}
	for _, p in parts do
		-- WellSites.origin gives the level frame on top of any part, turned only by its yaw.
		local frame = WellSites.origin(p)
		local hx, hz = p.Size.X / 2, p.Size.Z / 2
		if p.Name == "WellSite" then
			hx, hz = math.max(hx, WELL_HALF), math.max(hz, WELL_HALF)
		end
		table.insert(flats, {
			x = frame.Position.X,
			z = frame.Position.Z,
			rx = frame.RightVector.X,
			rz = frame.RightVector.Z,
			fx = frame.LookVector.X,
			fz = frame.LookVector.Z,
			hx = hx,
			hz = hz,
			ground = frame.Position.Y - s.GroundBelowTop,
		})
	end
	return flats
end

-- How far (x, z) is outside a flat spot's footprint; 0 inside it.
local function distanceOutside(f: Flat, x: number, z: number): number
	local dx, dz = x - f.x, z - f.z
	local ox = math.max(math.abs(dx * f.rx + dz * f.rz) - f.hx, 0)
	local oz = math.max(math.abs(dx * f.fx + dz * f.fz) - f.hz, 0)
	return math.sqrt(ox * ox + oz * oz)
end

local function smoothstep(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end

-- Layered Perlin noise, roughly -1 to 1, with features about `scale` studs across.
local function fbm(x: number, z: number, layer: number, scale: number, octaves: number): number
	local sum, amp, freq, norm = 0, 1, 1 / scale, 0
	for _ = 1, octaves do
		sum += amp * math.noise(x * freq, z * freq, layer)
		norm += amp
		amp *= 0.5
		freq *= 2
	end
	return math.clamp(2 * sum / norm, -1, 1)
end

local function snapDown(v: number): number
	return math.floor(v / RES) * RES
end

local function snapUp(v: number): number
	return math.ceil(v / RES) * RES
end

local function generate(terrain: Terrain)
	local started = os.clock()
	local s = readSettings(terrain)
	local flats = flatSpots(s)
	if #flats == 0 then
		warn("Park terrain: no WellSite or SpawnLocation parts in Workspace, so there's nowhere to build around.")
		return
	end
	if #WellSites.all() == 0 then
		warn("Park terrain: no WellSite markers found; building around the SpawnLocations only.")
	end

	-- Noise layers come from the seed; the offsets keep them off whole numbers, where math.noise is always 0.
	local hillLayer = s.Seed * 3.17 + 0.31
	local ridgeLayer = s.Seed * 3.17 + 1.73
	local patchLayer = s.Seed * 3.17 + 2.41

	-- The flat spots' bounds, and the terrain's: those bounds plus the margin, on the voxel grid.
	local innerMinX, innerMaxX, innerMinZ, innerMaxZ = math.huge, -math.huge, math.huge, -math.huge
	local lowest = math.huge
	for _, f in flats do
		-- The footprint's half-extent along world x and z, whatever way it's turned.
		local ex = math.abs(f.rx) * f.hx + math.abs(f.fx) * f.hz + s.ClearingSize
		local ez = math.abs(f.rz) * f.hx + math.abs(f.fz) * f.hz + s.ClearingSize
		innerMinX, innerMaxX = math.min(innerMinX, f.x - ex), math.max(innerMaxX, f.x + ex)
		innerMinZ, innerMaxZ = math.min(innerMinZ, f.z - ez), math.max(innerMaxZ, f.z + ez)
		lowest = math.min(lowest, f.ground)
	end
	local minX, maxX = snapDown(innerMinX - s.Margin), snapUp(innerMaxX + s.Margin)
	local minZ, maxZ = snapDown(innerMinZ - s.Margin), snapUp(innerMaxZ + s.Margin)
	local nx, nz = (maxX - minX) // RES, (maxZ - minZ) // RES

	-- The water's surface, chosen so a whole number of water voxels shows it exactly there (see SURFACE_LIFT).
	local water = if s.WaterDepth > 0 then snapDown(lowest - s.WaterDepth - SURFACE_LIFT) + SURFACE_LIFT else -math.huge

	local function heightAt(x: number, z: number): (number, number)
		local nearest, best, bestGround = math.huge, 0, 0
		local weights, sum = 0, 0
		for _, f in flats do
			local d = distanceOutside(f, x, z)
			nearest = math.min(nearest, d)
			local w = 1 - smoothstep((d - s.ClearingSize) / s.BlendDistance)
			if w > best then
				best, bestGround = w, f.ground
			end
			-- Between flat spots at different heights, the ground leans toward the nearer ones.
			local iw = 1 / (d * d + 100)
			weights += iw
			sum += iw * f.ground
		end
		local h = sum / weights

		-- Hills: none at a clearing, growing to full height over twice the blend distance.
		local rough = smoothstep((nearest - s.ClearingSize) / (2 * s.BlendDistance))
		h += rough * s.HillHeight * fbm(x, z, hillLayer, 160, 4)

		-- The ridge: rises over the outer 60% of the margin, its crest varying between half and one and a half
		-- times EdgeHeight.
		local ox = math.max(innerMinX - x, x - innerMaxX, 0)
		local oz = math.max(innerMinZ - z, z - innerMaxZ, 0)
		local ridge = smoothstep((math.sqrt(ox * ox + oz * oz) - 0.4 * s.Margin) / (0.6 * s.Margin))
		if ridge > 0 then
			h += ridge * s.EdgeHeight * (1 + 0.5 * fbm(x, z, ridgeLayer, 120, 3))
		end

		return h + (bestGround - h) * best, best
	end

	-- Heights for every column, with a ring of extra columns so slopes can be measured at the edges.
	local heights: { { number } } = {}
	local clearing: { { number } } = {}
	local top, bottom = -math.huge, math.huge
	for i = 0, nx + 1 do
		local hrow, crow = {}, {}
		heights[i], clearing[i] = hrow, crow
		local x = minX + (i - 0.5) * RES
		for k = 0, nz + 1 do
			local h, c = heightAt(x, minZ + (k - 0.5) * RES)
			hrow[k], crow[k] = h, c
			top, bottom = math.max(top, h), math.min(bottom, h)
		end
		if i % 32 == 0 then
			task.wait()
		end
	end

	-- What each column is made of: the surface voxel, and the layer below it.
	local surface: { { Enum.Material } } = {}
	local under: { { Enum.Material } } = {}
	for i = 1, nx do
		local srow, urow = {}, {}
		surface[i], under[i] = srow, urow
		local x = minX + (i - 0.5) * RES
		for k = 1, nz do
			local h = heights[i][k]
			local slope = math.max(
				math.abs(heights[i + 1][k] - heights[i - 1][k]),
				math.abs(heights[i][k + 1] - heights[i][k - 1])
			) / (2 * RES)
			local mat, below = Enum.Material.Grass, Enum.Material.Ground
			if h < water - 3 then
				mat, below = Enum.Material.Mud, Enum.Material.Mud
			elseif h < water + 1.5 then
				mat, below = Enum.Material.Sand, Enum.Material.Sand
			elseif slope > 1.1 then
				mat, below = Enum.Material.Rock, Enum.Material.Rock
			elseif slope > 0.65 then
				mat = Enum.Material.Ground
			elseif clearing[i][k] > 0.999 then
				-- Fully flat ground at a well or spawn: leafy grass, which Roblox doesn't sprout grass blades from,
				-- so the blades don't hide the well's pad.
				mat = Enum.Material.LeafyGrass
			elseif clearing[i][k] < 0.9 and fbm(x, minZ + (k - 0.5) * RES, patchLayer, 60, 2) > 0.25 then
				mat = Enum.Material.LeafyGrass
			end
			srow[k], urow[k] = mat, below
		end
	end

	-- The region to write: the new terrain's columns, from well below the lowest ground to above the highest,
	-- widened to cover the last run's terrain so none of it is left behind. Columns outside the new terrain
	-- become air.
	local lo = Vector3.new(minX, snapDown(bottom - 3 * RES), minZ)
	local hi = Vector3.new(maxX, snapUp(math.max(top, water)) + RES, maxZ)
	local lastMin, lastMax = terrain:GetAttribute(LAST_MIN), terrain:GetAttribute(LAST_MAX)
	if typeof(lastMin) == "Vector3" and typeof(lastMax) == "Vector3" then
		lo, hi = lo:Min(lastMin), hi:Max(lastMax)
	end
	local cols = (hi.X - lo.X) // RES
	local rows = (hi.Z - lo.Z) // RES
	local layers = (hi.Y - lo.Y) // RES
	local offX = (minX - lo.X) // RES -- new column i is region column i + offX
	local offZ = (minZ - lo.Z) // RES

	local Air, Water, Rock = Enum.Material.Air, Enum.Material.Water, Enum.Material.Rock
	for cx = 0, cols - 1, CHUNK do
		for cz = 0, rows - 1, CHUNK do
			local sx, sz = math.min(CHUNK, cols - cx), math.min(CHUNK, rows - cz)
			local mats, occs = table.create(sx), table.create(sx)
			for a = 1, sx do
				local i = cx + a - offX
				local mx, ox = table.create(layers), table.create(layers)
				mats[a], occs[a] = mx, ox
				for b = 1, layers do
					mx[b], ox[b] = table.create(sz), table.create(sz)
				end
				for c = 1, sz do
					local k = cz + c - offZ
					local inside = i >= 1 and i <= nx and k >= 1 and k <= nz
					local h = if inside then heights[i][k] else -math.huge
					for b = 1, layers do
						local y0 = lo.Y + (b - 1) * RES
						local fill = math.clamp((h - SURFACE_LIFT - y0) / RES, 0, 1)
						if fill > 0 then
							local depth = h - SURFACE_LIFT - (y0 + RES / 2)
							mx[b][c] = if depth < RES
								then surface[i][k]
								elseif depth < 3 * RES then under[i][k]
								else Rock
							ox[b][c] = fill
						elseif inside and y0 + RES + SURFACE_LIFT <= water then
							mx[b][c], ox[b][c] = Water, 1
						else
							mx[b][c], ox[b][c] = Air, 0
						end
					end
				end
			end
			local corner = lo + Vector3.new(cx * RES, 0, cz * RES)
			local region = Region3.new(corner, corner + Vector3.new(sx * RES, layers * RES, sz * RES))
			terrain:WriteVoxels(region, RES, mats, occs)
			task.wait()
		end
	end

	terrain:SetAttribute(LAST_MIN, Vector3.new(minX, lo.Y, minZ))
	terrain:SetAttribute(LAST_MAX, Vector3.new(maxX, hi.Y, maxZ))

	print(
		string.format(
			"Park terrain: built %d x %d studs around %d flat spots (ground %.0f to %.0f, water at %s) in %.1f s.",
			maxX - minX,
			maxZ - minZ,
			#flats,
			bottom,
			top,
			if water > -math.huge then string.format("%.0f", water) else "none",
			os.clock() - started
		)
	)
	local baseplate = Workspace:FindFirstChild("Baseplate")
	if baseplate and baseplate:IsA("BasePart") then
		print("Park terrain: the Baseplate can show through the low ground; delete it or hide it if it does.")
	end
end

local toolbar = plugin:CreateToolbar("Park terrain")
local button = toolbar:CreateButton(
	"Generate terrain",
	"Grow terrain around the WellSite markers, replacing what this button made before. Settings are attributes on Workspace.Terrain.",
	"",
	"Generate terrain"
)
button.ClickableWhenViewportHidden = true

local busy = false
button.Click:Connect(function()
	button:SetActive(false)
	if busy then
		return
	end
	if RunService:IsRunning() then
		warn("Park terrain: stop the playtest first; terrain made while playing isn't saved.")
		return
	end
	busy = true
	local recording = ChangeHistoryService:TryBeginRecording("Generate park terrain")
	local ok, err = pcall(generate, Workspace.Terrain)
	if not ok then
		warn("Park terrain failed: " .. tostring(err))
	end
	if recording then
		ChangeHistoryService:FinishRecording(
			recording,
			if ok then Enum.FinishRecordingOperation.Commit else Enum.FinishRecordingOperation.Cancel
		)
	end
	busy = false
end)
