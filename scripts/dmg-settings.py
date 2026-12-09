# dmgbuild settings for Rota's disk image (scripts/make-dmg.sh passes the
# defines): Rota on the left, Applications on the right, over the background
# drawn by scripts/dmg-background.swift. Icon centres match that drawing.
import os

app = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)
app_name = os.path.basename(app)

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = defines["icon"]  # noqa: F821
background = defines["background"]  # noqa: F821
hide_extension = [app_name]

# Height is the 400-point background plus the title bar.
window_rect = ((200, 140), (660, 428))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
include_icon_view_settings = True
include_list_view_settings = False
arrange_by = None
icon_size = 128
text_size = 13
label_pos = "bottom"
icon_locations = {app_name: (170, 205), "Applications": (490, 205)}
