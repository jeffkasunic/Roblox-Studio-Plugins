-- Where wells go. Wells sit on parts named "WellSite", placed in Studio as part of the park. The marker is the
-- ground around the well, so its material and colour are up to the place (it can also be made invisible).
-- The well's floor centre goes on top of the marker, facing the marker's front (its yaw only, so a tilted marker
-- still gives a level well).
-- The server reads the markers and tells clients where each well is, so clients never need the markers
-- themselves; with StreamingEnabled they don't have to be Persistent.

local Workspace = game:GetService("Workspace")

local NAME = "WellSite"

local WellSites = {}

-- Every marker in the place, in a fixed order (by full path), so well numbers stay the same between servers.
function WellSites.all(): { BasePart }
	local sites = {}
	for _, d in Workspace:GetDescendants() do
		if d.Name == NAME and d:IsA("BasePart") then
			table.insert(sites, d)
		end
	end
	table.sort(sites, function(a, b)
		return a:GetFullName() < b:GetFullName()
	end)
	return sites
end

-- The well's frame for a marker: its top face's centre, level, facing the marker's LookVector.
function WellSites.origin(site: BasePart): CFrame
	local top = (site.CFrame * CFrame.new(0, site.Size.Y / 2, 0)).Position
	local look = site.CFrame.LookVector * Vector3.new(1, 0, 1)
	if look.Magnitude < 1e-3 then
		look = Vector3.new(0, 0, -1) -- marker stood on end; face the world's default way
	end
	return CFrame.lookAt(top, top + look.Unit)
end

return WellSites
