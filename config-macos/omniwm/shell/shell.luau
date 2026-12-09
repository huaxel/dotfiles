-- Compact bottom bar with only workspace chips. Leave default/ app-managed.
return {
    profile = "default",
    profiles = {
        default = {
            theme = "native",
            leading = { "workspaces" },
            center = {},
            trailing = {},
            hiddenBarWidget = "hidden-bar",
            systemStatsWidget = "system-stats",
            workspaceBar = {
                position = "bottom",
                height = 24,
                fullWidth = false,
                hideEmptyWorkspaces = false,
                reserveLayoutSpace = true,
                transparentBackground = false,
                backgroundOpacity = 0,
                showItemBackgrounds = false,
                showAccentHighlights = true,
                solidBlackBackground = false,
                showLabels = true,
                xOffset = 0,
                yOffset = 0,
                systemStatsButton = false,
            },
        },
    },
}
