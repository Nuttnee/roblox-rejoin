--[[
  autorejoin.lua — tự rejoin TỪ TRONG GAME + anti-AFK.
  Dán vào executor (Delta/…) trong từng clone. Chạy ngay khi đã vào game/VIP.

  Cách hoạt động (không cần tắt app như bản bash):
   - Nhớ PlaceId + JobId của server đang ở (JobId = đúng instance VIP hiện tại).
   - Khi Roblox báo mất kết nối (GuiService.ErrorMessageChanged) hoặc hiện prompt
     "Reconnect", nó teleport lại ĐÚNG server cũ; fail thì về place.
   - Anti-AFK: chặn kick rảnh tay 20 phút.

  Không đụng cookie, không gửi gì ra ngoài, không điều khiển từ xa.
]]

local Players         = game:GetService("Players")
local TeleportService  = game:GetService("TeleportService")
local GuiService       = game:GetService("GuiService")
local CoreGui          = game:GetService("CoreGui")

local lp = Players.LocalPlayer
if not lp then
    Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
    lp = Players.LocalPlayer
end

local PLACE_ID = game.PlaceId
local JOB_ID   = game.JobId          -- instance hiện tại (VIP hay public đều đúng)
local rejoining = false

-- VirtualUser chỉ có ở client; bọc pcall cho chắc.
local VirtualUser = nil
pcall(function() VirtualUser = game:GetService("VirtualUser") end)

-- ---------- Anti-AFK: chặn kick 20 phút ----------
if VirtualUser then
    lp.Idled:Connect(function()
        pcall(function()
            VirtualUser:CaptureController()
            VirtualUser:ClickButton2(Vector2.new())
        end)
    end)
end

-- ---------- Rejoin ----------
local function doRejoin(why)
    if rejoining then return end
    rejoining = true
    warn("[autorejoin] mất kết nối (" .. tostring(why) .. ") -> rejoin...")
    task.wait(1)
    -- 1) Vào lại ĐÚNG instance cũ (giữ nguyên VIP server nếu còn tồn tại).
    local ok = pcall(function()
        TeleportService:TeleportToPlaceInstance(PLACE_ID, JOB_ID, lp)
    end)
    -- 2) Fail (server đã đóng) -> vào place (sẽ ra server công khai, không VIP).
    if not ok then
        pcall(function() TeleportService:Teleport(PLACE_ID, lp) end)
    end
    -- Nếu teleport cũng hỏng, thả cờ sau vài giây để thử lại lần sau.
    task.delay(10, function() rejoining = false end)
end

-- Tín hiệu 1: GuiService báo lỗi (disconnect/teleport failed).
GuiService.ErrorMessageChanged:Connect(function()
    doRejoin("ErrorMessageChanged")
end)

-- Tín hiệu 2: Teleport thất bại giữa chừng.
TeleportService.TeleportInitFailed:Connect(function(_, result, msg)
    doRejoin("TeleportInitFailed: " .. tostring(result) .. " " .. tostring(msg))
end)

-- Tín hiệu 3: tự dò prompt "Reconnect"/"Leave" rồi bấm Reconnect (cho các kiểu
-- disconnect không bắn ErrorMessageChanged). Quét nhẹ mỗi 2 giây.
task.spawn(function()
    while true do
        task.wait(2)
        local hit = false
        for _, d in ipairs(CoreGui:GetDescendants()) do
            if d:IsA("TextButton") and typeof(d.Text) == "string" then
                local t = string.lower(d.Text)
                if string.find(t, "reconnect") then
                    -- thử bấm nút bằng nhiều cách executor hỗ trợ.
                    pcall(function() d.Activated:Fire() end)
                    pcall(function() d.MouseButton1Click:Fire() end)
                    hit = true
                end
            end
        end
        if hit then doRejoin("prompt Reconnect") end
    end
end)

warn("[autorejoin] đã bật. PlaceId=" .. tostring(PLACE_ID) .. " JobId=" .. tostring(JOB_ID))
