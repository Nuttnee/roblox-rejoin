--[[
  autorejoin.lua — tự rejoin TỪ TRONG GAME + anti-AFK.
  Dán/đặt vào autoexec của executor (Delta) trong từng clone.

  Khi hiện popup "Disconnected / mất kết nối", Roblox có nút "Reconnect" (với các
  kiểu rớt kết nối). Script tìm nút đó và BẤM bằng VirtualInputManager (click
  đúng tọa độ — cách đáng tin nhất), nên Roblox tự kết nối lại đúng VIP server.
  Nếu không có nút Reconnect (bị kick/teleport fail) thì teleport lại place.
  Kèm anti-AFK chặn kick rảnh tay 20 phút.

  Không đụng cookie, không gửi gì ra ngoài, không điều khiển từ xa.
]]

local Players         = game:GetService("Players")
local TeleportService  = game:GetService("TeleportService")
local GuiService       = game:GetService("GuiService")
local CoreGui          = game:GetService("CoreGui")
local VIM              = game:GetService("VirtualInputManager")

local lp = Players.LocalPlayer
if not lp then
    Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
    lp = Players.LocalPlayer
end

local PLACE_ID = game.PlaceId
local JOB_ID   = game.JobId
local busy = false

-- ---------- Anti-AFK (chặn kick 20 phút) ----------
pcall(function()
    local VirtualUser = game:GetService("VirtualUser")
    lp.Idled:Connect(function()
        pcall(function()
            VirtualUser:CaptureController()
            VirtualUser:ClickButton2(Vector2.new())
        end)
    end)
end)

-- ---------- Bấm một nút GUI bằng tọa độ thật ----------
local function clickButton(b)
    local p
    local ok = pcall(function() p = b.AbsolutePosition + b.AbsoluteSize / 2 end)
    if not ok or not p then return end
    pcall(function()
        VIM:SendMouseButtonEvent(p.X, p.Y, 0, true,  game, 0)
        task.wait(0.06)
        VIM:SendMouseButtonEvent(p.X, p.Y, 0, false, game, 0)
    end)
    -- Dự phòng: firesignal (nếu executor có).
    if firesignal then
        pcall(function() firesignal(b.MouseButton1Click) end)
        pcall(function() firesignal(b.Activated) end)
    end
end

-- Nhận diện nút "kết nối lại" theo nhiều ngôn ngữ.
local WORDS = { "reconnect", "rejoin", "connect again", "kết nối lại", "tham gia lại", "vào lại" }
local function isReconnect(t)
    t = string.lower(tostring(t))
    for _, w in ipairs(WORDS) do
        if string.find(t, w, 1, true) then return true end
    end
    return false
end

-- Tìm nút Reconnect trong popup và bấm. Trả về true nếu có bấm.
local function clickReconnect()
    local hit = false
    for _, d in ipairs(CoreGui:GetDescendants()) do
        if (d:IsA("TextButton") or d:IsA("ImageButton")) then
            local vis = true
            pcall(function() vis = d.Visible end)
            if vis then
                local t = ""
                pcall(function() t = d.Text or "" end)
                if isReconnect(t) then
                    warn("[autorejoin] bấm nút: " .. t)
                    clickButton(d)
                    hit = true
                end
            end
        end
    end
    return hit
end

-- Teleport lại (khi không có nút Reconnect, vd bị kick).
local function teleportBack()
    local ok = pcall(function()
        TeleportService:TeleportToPlaceInstance(PLACE_ID, JOB_ID, lp)
    end)
    if not ok then
        pcall(function() TeleportService:Teleport(PLACE_ID, lp) end)
    end
end

-- Xử lý khi phát hiện rớt: ưu tiên bấm Reconnect, không có thì teleport.
local function handleDisconnect(why)
    if busy then return end
    busy = true
    warn("[autorejoin] rớt (" .. tostring(why) .. ") -> xử lý")
    if not clickReconnect() then
        teleportBack()
    end
    task.delay(8, function() busy = false end)
end

-- Tín hiệu lỗi (teleport fail, một số kiểu disconnect).
pcall(function()
    GuiService.ErrorMessageChanged:Connect(function()
        handleDisconnect("ErrorMessageChanged")
    end)
end)
pcall(function()
    TeleportService.TeleportInitFailed:Connect(function(_, result, msg)
        handleDisconnect("TeleportInitFailed " .. tostring(result))
    end)
end)

-- Poll liên tục: hễ thấy popup có nút Reconnect thì bấm ngay (bắt mọi kiểu rớt
-- kể cả loại không bắn ErrorMessageChanged).
task.spawn(function()
    while true do
        task.wait(1)
        pcall(function()
            for _, d in ipairs(CoreGui:GetDescendants()) do
                if (d:IsA("TextButton") or d:IsA("ImageButton")) then
                    local t = ""
                    pcall(function() t = d.Text or "" end)
                    if isReconnect(t) then
                        handleDisconnect("poll")
                        break
                    end
                end
            end
        end)
    end
end)

warn("[autorejoin] đã bật. PlaceId=" .. tostring(PLACE_ID) .. " JobId=" .. tostring(JOB_ID))
