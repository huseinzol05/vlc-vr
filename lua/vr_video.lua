--[[ VR Video: the layout window of vlc-vr (VLC > Extensions > VR Video).

Lua cannot change the picture or read keys in VLC, so the work is done by
libvrview_plugin.dylib. This window only tells it which layout to
use. It is a window and not a submenu because VLC for macOS does not keep the
submenus of extensions up to date. ]]

local modes = { -- the numbers are those of src/vr_mode.h
  { 2, "180 side by side" },
  { 3, "180 side by side, fisheye (round pictures)" },
  { 4, "180 top/bottom" },
  { 5, "180 mono" },
  { 6, "180 mono, fisheye" },
  { 7, "360 mono" },
  { 8, "360 top/bottom" },
  { 9, "360 side by side" },
  { 1, "Off (flat)" },
}

function descriptor()
  return {
    title = "VR Video",
    version = "1.0",
    author = "vlc-vr",
    shortdesc = "VR Video",
    description = "Watch VR180 and 360 video on a normal screen. Arrow keys look "
      .. "around, + and - zoom, 0 looks ahead again, V changes the layout, "
      .. "B changes the eye.",
    capabilities = {},
  }
end

local dialog

local function choose(mode)
  vlc.var.set(vlc.object.libvlc(), "vr-request", mode)
  vlc.deactivate() -- closes the window, so the arrow keys go to the video again
end

function activate()
  local current = vlc.var.get(vlc.object.libvlc(), "vr-current")
  dialog = vlc.dialog("VR Video")
  if not current or current == 0 then
    dialog:add_label("Play a VR video first, then open this window again.", 1, 1)
    dialog:add_button("Close", vlc.deactivate, 1, 2)
  else
    dialog:add_label("How is this video made? (V in the video steps through these)", 1, 1)
    for i, mode in ipairs(modes) do
      local mark = mode[1] == current and "> " or ""
      dialog:add_button(mark .. mode[2], function() choose(mode[1]) end, 1, i + 1)
    end
  end
  dialog:show()
end

function deactivate()
  if dialog then
    dialog:delete()
    dialog = nil
  end
end

function close() vlc.deactivate() end
function meta_changed() end
