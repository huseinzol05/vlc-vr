--[[ VR Video: the menu of vlc-vr (VLC > Extensions > VR Video).

Lua cannot change the picture or read keys in VLC, so the work is done by
libvrview_plugin.dylib. This menu only tells it which layout to use. ]]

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
    capabilities = { "menu" },
  }
end

function activate() end
function deactivate() end
function close() vlc.deactivate() end
function meta_changed() end

function menu()
  local names = {}
  for i, mode in ipairs(modes) do names[i] = mode[2] end
  return names
end

function trigger_menu(id)
  local libvlc = vlc.object.libvlc()
  local current = vlc.var.get(libvlc, "vr-current")
  if not current or current == 0 then
    vlc.msg.warn("no VR output: play a video first, or install libvrview_plugin.dylib")
    if vlc.object.vout() then
      vlc.osd.message("VR: this video does not use the VR plugin", nil, "top-right", 3000000)
    end
    return
  end
  vlc.var.set(libvlc, "vr-request", modes[id][1])
end
