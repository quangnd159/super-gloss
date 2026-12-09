# dmgbuild settings for the Super Gloss disk image; release.sh passes the paths:
#   dmgbuild -s settings.py -D app=<Super Gloss.app> -D background=<tiff> -D icon=<volume icns> "Super Gloss" <out.dmg>
# Window size and icon centres must match background.swift.
import os.path

application = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)
appname = os.path.basename(application)

format = "UDZO"
filesystem = "HFS+"
files = [application]
symlinks = {"Applications": "/Applications"}
icon = defines["icon"]  # noqa: F821
background = defines["background"]  # noqa: F821

# 468 tall: the toolbar Finder shows from macOS 26 plus 400pt of background.
window_rect = ((200, 120), (660, 468))
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
show_icon_preview = False
include_icon_view_settings = True

icon_size = 128
text_size = 13
arrange_by = None
label_pos = "bottom"
hide_extensions = [appname]
icon_locations = {appname: (170, 190), "Applications": (490, 190)}
