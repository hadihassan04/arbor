# dmgbuild settings for Arbor's install window. Paths come in with -D from Scripts/make-dmg.sh.
# Icon positions must match the branch line drawn in background.html.
import os.path

app = defines["app"]
files = [app]
symlinks = {"Applications": "/Applications"}
icon = defines["icon"]
background = defines["background"]

format = "ULMO"            # LZMA: smallest download, opens on macOS 10.15+
filesystem = "APFS"
size = None

window_rect = ((200, 160), (660, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
include_icon_view_settings = True

arrange_by = None
icon_size = 112
text_size = 13
label_pos = "bottom"
icon_locations = {
    os.path.basename(app): (180, 176),
    "Applications": (480, 216),
    # Out of sight for people who show hidden files in Finder.
    ".background.tiff": (180, 720),
    ".VolumeIcon.icns": (480, 720),
    ".DS_Store": (780, 720),
    ".fseventsd": (780, 720),
}
hide_extensions = [os.path.basename(app)]
