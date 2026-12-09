local settings = require("../../config-macos/omniwm/settings")
local shell = require("../../config-macos/omniwm/shell/shell")

for _, key in {
    "monitorBarOverrides", "monitorOrientationOverrides", "monitorNiriOverrides",
    "monitorDwindleOverrides", "monitorGapOverrides",
} do
    local overrides = settings[key]
    if overrides ~= nil then
        assert(type(overrides) == "table", "Expected an override array: " .. key)
        for index in overrides do
            assert(type(index) == "number" and index % 1 == 0 and index >= 1 and index <= #overrides,
                "Expected an override array: " .. key)
        end
    end
end

local hex = "%x"
local uuid = "^" .. table.concat({ hex:rep(8), hex:rep(4), hex:rep(4), hex:rep(4), hex:rep(12) }, "%-") .. "$"
for _, section in { "workspaces", "appRules" } do
    for _, entry in settings[section] do
        assert(entry.id == nil or entry.id:match(uuid), "Invalid UUID in " .. section)
    end
end

local ids, bindings = {}, {}
for _, hotkey in settings.hotkeys do
    local id, binding = hotkey.id, hotkey.binding
    assert(not ids[id], "Duplicate action ID: " .. id)
    assert(not id:match("^setContainerPrimarySpan%.") and not id:match("^setWindowPrimarySpan%.")
        and not id:match("^setWindowSecondarySpan%."), "Retired action ID: " .. id)
    ids[id] = true
    -- Default and Unassigned are directives, not key chords.
    if binding and binding ~= "Unassigned" and binding ~= "Default" then
        assert(not bindings[binding], "Duplicate binding: " .. binding)
        bindings[binding] = true
    end
end
for _, action in { "resizeContainerPrimarySpan", "resizeWindowPrimarySpan", "resizeWindowSecondarySpan" } do
    for _, direction in { "shrink", "grow" } do
        local id = action .. "." .. direction
        assert(ids[id], "Missing action ID: " .. id)
    end
end

assert(shell.profile == "default", "OmniShell must use the bundled default profile")
local style = shell.profiles.default
assert(#style.leading == 1 and style.leading[1] == "workspaces", "Bar must show only workspaces")
assert(next(style.center) == nil and next(style.trailing) == nil, "Bar must have no other widgets")
assert(style.hiddenBarWidget == "hidden-bar", "Shell must retain Hidden Bar integration")
for _, bar in { settings.workspaceBar, style.workspaceBar } do
    assert(bar.position == "bottom" and bar.height == 24 and bar.fullWidth == false, "Bar must be compact and at the bottom")
    assert(bar.reserveLayoutSpace == true, "Bar must reserve layout space")
    assert(bar.hideEmptyWorkspaces == false, "Bar must show all workspaces")
end
assert(not table.find(settings.hiddenBar.hiddenBundleIDs, "io.tailscale.ipn.macsys"),
    "Tailscale must remain visible in the native menu bar")

print("OmniWM Luau checks passed")
