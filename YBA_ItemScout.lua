--!nocheck
--[[
YBA Item Scout 4.6  |  один Luau-файл для Delta / MuMu (Android) / YBA (общий мир)

Назначение: консервативный сбор предметов, у которых в живом Workspace есть включённый
ProximityPrompt (прямо в BasePart или внутри Model, как у предметов YBA). Скрипт НЕ является
обходом античита и не обещает отсутствие киков.
Он ограничивает поведение: обычная ходьба Humanoid, один активный запрос, паузы, учёт
реальной дистанции/видимости. Сначала нажмите [Диагностика], затем [Старт] на тестовом
аккаунте. Если ActionText предметов не распознан, в диагностике будет видно, что менять.
--]]

local ENV = nil
if type(getgenv) == "function" then
    local ok, env = pcall(getgenv)
    if ok and type(env) == "table" then ENV = env end
end
if ENV and type(ENV.YbaItemScoutDestroy) == "function" then
    pcall(ENV.YbaItemScoutDestroy)
end

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local PathfindingService = game:GetService("PathfindingService")
local CoreGui = game:GetService("CoreGui")
local CollectionService = game:GetService("CollectionService")
local ProximityPromptService = game:GetService("ProximityPromptService")

-- ============================================================================
-- 1. КОНФИГУРАЦИЯ. Все лимиты ниже — стартовые допущения, НЕ лимиты сервера YBA.
-- ============================================================================
local CONFIG = {
    -- "Teleport" = перенос к цели способом из вашего файла 123 (CFrame + временный
    -- Anchored + удержание до отката). Это НЕ штатное движение и НЕ обход античита:
    -- телепорт может проверяться сервером. "Walk" = только Humanoid:MoveTo.
    TravelMode = "Teleport",
    Teleport = {
        -- Ядро движения из work: без мгновенного рывка по умолчанию идём шагами.
        -- "steps" | "hops" | "instant" | "auto". instant/hops здесь не пользуются
        -- античит-хуками из work: это только способы записи CFrame.
        TPMode = "steps",
        StepSize = 50.0,          -- размер шага как в work.TPMode="steps"
        StepDelay = 0.05,
        MaxFlightTime = 4.0,
        HopSize = 350.0,
        HopDelay = 0.04,
        DisableCollisionDuringFlight = true, -- CanCollide HRP=false только на шагах, затем восстановление
        RollbackDistance = 120.0, -- как в work: далеко от цели после удержания = откат
        HoldDuration = 1.2,       -- удержание позиции каждый RenderStepped (work)
        LiftHeight = 4.0,         -- подъём над найденным полом
        FloorCheckDepth = 220.0,
        FallbackRayTopY = 1500.0,
        FallbackRayDepth = 4000.0,
        AnchorDuringTeleport = false, -- work: Anchored=false по умолчанию, чтобы не усиливать откат
        DisableBodyMovers = true,
        RequestStream = true,     -- RequestStreamAroundAsync для дальних областей
        RequestStreamMinDist = 250.0,
        SettleTimeout = 3.0,      -- ждать приземления после снятия удержания
        StreamWait = 0.55,        -- дать шанс загрузиться Items после переноса патруля
        MaxPerMinute = 30,        -- собственный консервативный предохранитель, не лимит YBA
        RateWindow = 60.0,
        MaxSettleRetry = 3,       -- повтор мельче/выше при откате/провале, как в work
        Debug = false,
    },
    -- v4.6: умная маршрутизация БЕЗ изменения частоты запросов, удержания и скорости полёта.
    -- 1) До телепорта отсеиваем цель, если пол под ней оказывается сильно выше/ниже
    --    самой точки prompt: это крыша/этаж, куда герой приземлится мимо предмета.
    -- 2) После телепорта проверяем фактическую достижимость prompt с места посадки,
    --    а не только расстояние до точки назначения. Если сервер откатил/задержал
    --    персонажа далеко от предмета, запоминаем это место как плохую площадку.
    -- 3) Новые предметы в уже отмеченной плохой площадке пропускаются на время
    --    cooldown, поэтому не тратят телепорты и время на повторные холостые рейсы.
    Routing = {
        Enabled = true,
        BadSpotGrid = 3.0,             -- studs: округление координат площадки до сетки
        BadSpotCooldown = 300.0,       -- сек: первый карантин проблемной площадки
        BadSpotMaxCooldown = 1800.0,   -- сек: предел роста при повторных промахах
        MaxLandingVerticalGap = 6.0,   -- studs: допустимая разница между Y посадки и Y предмета
    },
    -- Как отличать предметы от декора. Активный prompt может лежать непосредственно
    -- в BasePart либо в Model/Folder внутри Model (якорь — PrimaryPart/крупнейшая часть).
    -- Пути/теги — явные фильтры. Пусто = авто по активному ProximityPrompt + ActionText.
    -- Примеры (включать только после проверки кнопкой "Диагностика"):
    -- Paths = {{ "Workspace", "Item_Spawns", "Items", mode = "descendants" }}
    -- Paths = {{ "Workspace", "Папка", mode = "descendants" }}
    -- Tags = {"ваш_тег"}
    Paths = {},
    Tags = {},
    RequirePickupAction = true,
    -- Слова только для распознавания действия подбора в тексте prompt. Это эвристика,
    -- не имена предметов и не подтверждение для конкретной сборки.
    PickupWords = { "pick", "collect", "take", "grab", "подобр", "собр", "взять", "забрать" },
    AcceptAnyPromptInExplicitPath = true,
    ScanBudgetMs = 1.25,        -- максимум времени кооперативного скана за один кадр
    ScanInterval = 1.4,         -- сек между локальными пространственными запросами
    ScanRadius = 140,           -- studs для GetPartBoundsInRadius; НЕ радиус стриминга игры
    ValidateBatch = 24,         -- сколько записей перепроверять за кадр
    SpatialPartCap = 240,
    MaxTracked = 320,
    MaxIndexNodes = 150000,
    -- Движение: только штатные Humanoid:Move / PathfindingService, без смены свойств.
    AgentRadius = 2.0, AgentHeight = 5.0, AgentCanJump = true,
    AgentMaxSlope = 45, WaypointSpacing = 4,
    MoveInterval = 0.08,        -- штатный темп обновления цели Humanoid:MoveTo (не speed hack)
    MoveLimit = 20, MoveWindow = 2.0, -- не более 20 обновлений за 2 с (в среднем 10/с)
    WaypointRadius = 0.95,      -- ближе к промежуточной точке, чтобы не срезать углы
    ArrivalRadius = 0.55,       -- финиш пути к предмету; взаимодействие решает pickupReady
    AllowStandardJump = true,   -- только Humanoid:ChangeState(Jumping) по waypoint/при заторе
    MaxJumpTries = 8,           -- на один маршрут; застревание ограничено отдельно
    PathMaxAge = 4.0,           -- маршрут, который считался дольше, не используется
    MaxWaypoints = 192,
    MaxReplans = 4, MaxRouteSeconds = 65, StuckWindow = 2.2,
    RespawnSettle = 1.0,        -- пауза после привязки к новому Humanoid
    -- Подбор. Одна заявка на объект, затем обязательное наблюдение.
    MinGap = 2.2, Jitter = 0.25,    -- сек между фактическими попытками + случайный разброс
    WindowCount = 4, WindowSeconds = 12.0, -- не более 4 заявок за 12 сек
    PreDelay = 0.18,                -- подготовительная пауза до вызова (плюс jitter)
    RangeMargin = 0.70,             -- запас от MaxActivationDistance (studs)
    MaxVerticalDiff = 4.5,          -- реалистичная разница высот у точки взаимодействия
    MaxHoldDuration = 0.30,         -- большие HoldDuration не поддерживаем в базовом режиме
    RequireFloor = true,            -- перед взаимодействием должен быть виден пол под ногами
    FloorCheckDepth = 8.0,          -- studs вниз от корня для проверки опоры
    VerifySeconds = 1.1,            -- окно наблюдения после вызова
    VanishSettle = 0.30,            -- сколько ещё ждать подтверждение после исчезновения
    PostResultCooldown = 0.35,      -- короче после результата; темп всё равно ограничен Rate
    -- Автоматического повтора нет: один Instance расходует одну автоматическую заявку.
    ManualBackoff = { 5.0, 11.0 },  -- пауза перед 1-м и 2-м ручным повтором
    MaxManualAttempts = 3,          -- всего включая первую
    AdaptiveGapFactor = 0.30,       -- рост интервала за каждый уровень деградации
    AdaptiveMaxLevel = 3,
    -- Фактическое появление Tool в Backpack/Character после заявки — наблюдаемый
    -- инвентарный признак, а не догадка по исчезновению prompt. Он снимает
    -- деградацию темпа только после реального роста инвентаря.
    InventoryFeedback = true,
    RateConfirmStep = 2,            -- на сколько уровней быстрее восстанавливаться после подтверждения
    UnreachableCooldown = 18.0,     -- не долбить одну и ту же недостижимую цель
    MaxTargetDistance = 500,        -- не идти к цели с прямой дистанцией выше (studs)
    MaxPathTries = 3,               -- сколько ближайших целей проверить Pathfinding за выбор
    -- Патруль только приближает к областям, где раньше наблюдались выпадения, чтобы
    -- Roblox загрузил живые объекты. Координаты опорных точек НИКОГДА не являются
    -- целями подбора: цель — только реально найденный активный prompt.
    -- Автопродажа переполненных ресурсов через обычный диалог ShiftPlox.
    -- Лимиты: живой инвентарь 24–25.12 + публичные страницы YBA Wiki (max_amount).
    -- Имена ключей = реальные Tool.Name из Backpack/Character, сравнение регистронезависимое.
    -- Значения для аккаунта БЕЗ 2x Inventory; с геймпассом некоторые лимиты x2 (см. комментарии).
    -- Удалите/закомментируйте строку типа, если не хотите его автопродажу.
    Sell = {
        Enabled = true,
        Caps = {
            -- Ресурсы и предметы, лимит которых подтверждён живым инвентарём:
            ["Mysterious Arrow"] = 25,                    -- живой лимит 25
            ["Rokakaka"] = 25,                            -- живой лимит 25 (50 с 2x Inventory)
            ["Gold Coin"] = 45,                           -- живой лимит 45 (90 с 2x Inventory)
            -- Остальные продаваемые типы, лимиты из YBA Wiki:
            ["Diamond"] = 30,
            ["Pure Rokakaka"] = 10,
            ["Quinton's Glove"] = 10,                     -- также даёт Boxing; продажа расходует предмет
            ["Dio's Diary"] = 10,
            ["Rib Cage of The Saint's Corpse"] = 20,
            ["Left Arm of The Saint's Corpse"] = 5,       -- 10 с 2x Inventory
            ["Heart of The Saint's Corpse"] = 5,          -- 10 с 2x Inventory; очень редкий
            ["Pelvis of The Saint's Corpse"] = 5,         -- 10 с 2x Inventory; очень редкий
            ["Green Baby"] = 5,
            ["Ancient Scroll"] = 10,                      -- боевой/spec-инструмент; продажа расходует его
            ["Steel Ball"] = 10,                          -- оружие Spin
            ["Stone Mask"] = 10,
            ["Caesar's Headband"] = 10,                   -- Hamon-инструмент
            -- Не добавлены намеренно:
            -- Clackers — лимит стопки в вики не указан;
            -- Zeppeli's Hat — страница предмета говорит, что ShiftPlox не покупает;
            -- Christmas Present — Unsellable, его открывают, а не продают;
            -- Requiem Arrow, Redeemed-варианты и gamepass-предметы — не продаются.
        },
        Quantity = "all",         -- "all" = «Я продам ВСЁ это.» для данного типа
        MerchantName = "ShiftPlox, The Travelling Merchant",
        EquipSettle = 0.35,
        DialogTimeout = 8.0,
        ResultTimeout = 4.0,
        ClickOffsets = { { 3, 59 }, { 4, 59 }, { 3, 64 }, { 3, 54 }, { 0, 0 }, { 8, 59 }, { -2, 59 } },
        MaxPerMinute = 6,
        RetryCooldown = 25.0,
        Debug = false,
    },
    -- Автопокупка Lucky Arrow в обычном внутриигровом магазине YBA (ShopGui).
    -- Живая структура 27.12.2026: HUD.Main.ToggleStore.MouseButton1Click открывает
    -- ShopGui.Window; карточка → Action.MouseButton1Click → Confirm → Yes.
    -- Цена на карточке и в окне подтверждения проверяется до нажатия Yes.
    AutoBuyLucky = {
        Enabled = true,
        ItemName = "Lucky Arrow",
        Price = 75000,            -- живая цена карточки: $75,000 за x1
        TriggerInventory = 0,     -- 0 = покупать при любой нехватке до максимума; 8 = только последнюю девятую
        MaxInventory = 9,         -- максимум, который держим: 9 Lucky Arrows; при 9/9 покупки прекращаются
        GoalMoney = 1000000,      -- после покупки (и до неё) копим до $1,000,000
        CheckInterval = 0.40,     -- как часто перечитывать деньги/стрелы для статистики
        OpenTimeout = 4.0,
        ShopSettle = 0.80,        -- дать окну магазина/обработчикам карточек стабилизироваться перед Action
        ConfirmTimeout = 4.0,
        ResultTimeout = 4.0,
        RetryCooldown = 20.0,     -- пауза после неудачной попытки, фарм при этом продолжается
        Debug = false,
    },
    Patrol = {
        Enabled = true,
        RevisitDelay = 75.0,         -- не возвращаться в пройденную точку раньше (сек)
        FailCooldown = 25.0,         -- пауза для точки без маршрута/с застреванием
        PreemptCooldown = 6.0,       -- короткая пауза, если патруль прерван находкой
        MaxRouteSeconds = 110.0,     -- пеший предел одного перехода (не лимит сервера)
        ArriveRadius = 4.0,          -- горизонтальный радиус достижения опорной области
        UseMoveTo = true,            -- единый штатный Humanoid:MoveTo для патруля и подхода к предмету
        Debug = false,               -- true = подробный лог каждого перемещения
    },
    Feedback = nil,                 -- опциональный внешний адаптер; встроенный inventory-признак выше
    StepSleep = 0.04,
    -- Автозапуск фарма после реальной загрузки мира. Кнопка «Старт» остаётся:
    -- после ручных Паузы/Стоп автозапуск больше не срабатывает до перезапуска скрипта.
    AutoStart = {
        Enabled = true,
        Delay = 1.0,             -- подождать устойчивый Running/готовый персонаж в игре
    },
    -- Автонажатие кнопки Play в главном меню YBA (LoadingScreen → … → Play).
    -- Сначала пробуем firesignal(MouseButton1Click/Activated), затем реальный
    -- клик VirtualInputManager по координатам найденной кнопки. Это автоматизация
    -- обычного входа в игру, не обход банов/капчи/аккаунт-челленджей Roblox.
    AutoPlay = {
        Enabled = true,
        MenuSettle = 0.8,        -- дать меню дорисоваться перед первым кликом
        RetryDelay = 2.2,        -- пауза между попытками нажатия
        MaxAttempts = 8,         -- затем остановиться и попросить нажать Play вручную
        Signals = { "MouseButton1Click", "Activated" },
        UseFiresignal = true,
        UseVimFallback = true,
        VimOffset = { 4, 59 },   -- поправка Roblox GUI→VIM в MuMu (та же, что у продавца)
        FallbackLogical = { 193, 433 }, -- запасная точка Play для 1600×900, если AbsolutePosition пуст
        Debug = false,           -- true = печатать в logcat подробный дамп GUI меню для отладки
    },
    -- В YBA при запуске два экрана: сначала «Загрузка ресурсов» (LoadingScreen1,
    -- «Нажмите, чтобы пропустить»), затем главное меню с Play. Пока грузятся
    -- ресурсы, Play ещё нельзя нажимать; ждём либо завершения, либо мягко
    -- пропускаем экран загрузки тем же VirtualInputManager-кликом по подсказке.
    AutoSkip = {
        Enabled = true,
        Delay = 2.0,             -- подождать появления экрана загрузки перед skip-кликом
        RetryDelay = 3.0,
        MaxAttempts = 4,
        ScreenPoint = { 0.75, 0.888 }, -- доля viewport: (800, 533) при 1066×600; проверено на MuMu
    },
    -- UI: компактная тёмная панель слева сверху; X/Y подстраиваются под экран.
    UI = { X = 12, Y = 74, Width = 356, Height = 372 },
    Debug = false,
    WriteLog = true, LogFile = "YBA_ItemScout_last.log",
}

-- ============================================================================
-- 2. ОБЩИЕ ХЕЛПЕРЫ
-- ============================================================================
local function finite(x) return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge end
local function vector(v)
    return typeof(v) == "Vector3" and finite(v.X) and finite(v.Y) and finite(v.Z)
end
local function vecDist(a, b)
    if not vector(a) or not vector(b) then return math.huge end
    return (a - b).Magnitude
end
local function flatDist(a, b)
    if not vector(a) or not vector(b) then return math.huge end
    return math.sqrt((a.X - b.X) ^ 2 + (a.Z - b.Z) ^ 2)
end
local function safeGet(o, key)
    if o == nil then return nil end
    local ok, v = pcall(function() return o[key] end)
    if ok then return v end -- важно: false — валидное значение (Visible=false и т.п.)
    return nil
end
local function classOf(o) return safeGet(o, "ClassName") or "" end
local function parentOf(o) return safeGet(o, "Parent") end
local function isA(o, name)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsA(name) end)
    return ok and v == true
end
local function descOf(o, ancestor)
    if o == nil or ancestor == nil then return false end
    local ok, v = pcall(function() return o:IsDescendantOf(ancestor) end)
    return ok and v == true
end
local function findFirst(o, name)
    if o == nil then return nil end
    local ok, v = pcall(function() return o:FindFirstChild(name) end)
    return ok and v or nil
end
local function findClass(o, name)
    if o == nil then return nil end
    local ok, v = pcall(function() return o:FindFirstChildOfClass(name) end)
    return ok and v or nil
end
local function childrenOf(o)
    if o == nil then return {} end
    local ok, v = pcall(function() return o:GetChildren() end)
    if ok and type(v) == "table" then return v end
    return {}
end
local function lower(s) return string.lower(tostring(s or "")) end
local function fmt(n) return finite(n) and string.format("%.2f", n) or "—" end
local function clamp(x, a, b) if x < a then return a elseif x > b then return b else return x end end
local function contains(list, item)
    for i = 1, #list do if list[i] == item then return true end end
    return false
end
local function limitedChildren(o, limit)
    local result = childrenOf(o)
    if #result > limit then
        local cut = {}
        for i = 1, limit do cut[i] = result[i] end
        return cut, true
    end
    return result, false
end

local API = { fire = nil, fireName = "fireproximityprompt", writefile = nil, firesignal = nil, vim = nil, autoResolved = false }
-- Forward declarations: read-only inventory/money helpers are used by diagnostics
-- and by the seller implemented below.
local sellCountTools, sellReadMoney, Buyer
do
    local direct = nil
    if type(rawget) == "function" and type(getfenv) == "function" then
        local ok, v = pcall(function() return rawget(getfenv(), "fireproximityprompt") end)
        if ok then direct = v end
    end
    if type(direct) ~= "function" and ENV then
        local ok, v = pcall(function() return rawget(ENV, "fireproximityprompt") end)
        if ok then direct = v end
    end
    if type(direct) == "function" then API.fire = direct end
    local wf = nil
    if type(rawget) == "function" and type(getfenv) == "function" then
        local ok, v = pcall(function() return rawget(getfenv(), "writefile") end)
        if ok then wf = v end
    end
    if type(wf) ~= "function" and ENV then
        local ok, v = pcall(function() return rawget(ENV, "writefile") end)
        if ok then wf = v end
    end
    if type(wf) == "function" then API.writefile = wf end
end

-- ============================================================================
-- 3. СОСТОЯНИЕ, СЧЁТЧИКИ, ЛОГ
-- ============================================================================
local S = {
    started = false, destroyed = false, generation = 0, runSerial = 0,
    running = false, boundChar = nil, boundAt = 0, route = nil, target = nil,
    seen = {}, attempts = {}, ui = nil, connections = {}, logs = {},
    preview = {}, previewReady = false, indexStack = {}, indexVisited = 0,
    indexTruncated = false, indexDone = false, eventQueue = {}, spatialAt = -math.huge,
    validateCursor = 1, lastUiAt = -math.huge, currentRouteStatus = "",
    worker = nil, diagnostic = false, inFlight = nil,
    charSerial = 0,
    -- Автозапуск и авто-Play (v3.5).
    autoArmed = CONFIG.AutoStart.Enabled == true,
    autoReadySince = nil, autoStartedByAuto = false, autoStartAt = nil,
    autoMenuSince = nil, autoMenuAttempts = 0, autoLastAttemptAt = -math.huge,
    autoClickPending = false, autoExhausted = false, autoLaunching = false,
    autoLastMethod = nil, autoMenuActive = false, autoStartAtWall = nil, autoAttemptsTotal = 0,
    autoSkipSince = nil, autoSkipAttempts = 0, autoSkipLastAt = -math.huge,
    autoLastPollAt = nil, autoNextFallbackScanAt = -math.huge,
}
local saveLog -- определяется после UI
local C = {
    sent = 0, attempts = 0, confirmed = 0, unknown = 0, ignored = 0,
    visibilityLost = 0, unavailable = 0, skipped = 0, errors = 0,
    triggeredSignals = 0, sentTimes = {}, lastFailureAt = 0, level = 0,
    salesCompleted = 0, itemsSold = 0, moneyGained = 0, salesFailed = 0, saleTimes = {},
    inventoryConfirmed = 0,
    luckyBought = 0, luckySpent = 0, luckyBuyFailures = 0,
}
local Clock = os.clock
local function now() return Clock() end
local function logLine(text)
    local line = string.format("%.3f  %s", now(), tostring(text))
    table.insert(S.logs, line)
    while #S.logs > 80 do table.remove(S.logs, 1) end
    if CONFIG.Debug then print("[YBA-SCOUT] " .. tostring(text)) end
end
local function setStatus(short, detail)
    S.shortStatus = short
    S.detailStatus = detail or ""
    if S.ui and S.ui.status then
        pcall(function() S.ui.status.Text = short end)
    end
    if detail and CONFIG.Debug then logLine(short .. (detail ~= "" and (" | " .. detail) or "")) end
end
local function aliveGen(gen)
    return S.started and not S.destroyed and S.running and S.generation == gen
end
local function isLocalCharacter(obj)
    local pl = Players.LocalPlayer
    local ch = pl and safeGet(pl, "Character") or nil
    return ch ~= nil and (obj == ch or descOf(obj, ch))
end
local function isAnyCharacter(obj)
    local ch = Players.LocalPlayer and safeGet(Players.LocalPlayer, "Character") or nil
    if ch and (obj == ch or descOf(obj, ch)) then return true end
    local active = S.activeCharacter
    if active and (obj == active or descOf(obj, active)) then return true end
    local ok, all = pcall(function() return Players:GetPlayers() end)
    if ok and type(all) == "table" then
        for _, pl in ipairs(all) do
            local pc = safeGet(pl, "Character")
            if pc and (obj == pc or descOf(obj, pc)) then return true end
        end
    end
    return false
end

-- ============================================================================
-- 4. МИР И ПЕРСОНАЖ
-- ============================================================================
local function extractCharacter(ch)
    if typeof(ch) ~= "Instance" then return nil, "это не Instance (typeof=" .. typeof(ch) .. ")" end
    local h = findClass(ch, "Humanoid") or findFirst(ch, "Humanoid")
    local r = findFirst(ch, "HumanoidRootPart") or findFirst(ch, "RootPart")
    if not r then
        local primary = safeGet(ch, "PrimaryPart")
        if isA(primary, "BasePart") then r = primary end
    end
    if not h or not r then
        return nil, "жду Humanoid и HumanoidRootPart (humanoid=" .. tostring(h ~= nil)
            .. ", root=" .. tostring(r ~= nil) .. ")"
    end
    local okA, pos, hp, walk = pcall(function()
        return r.Position, h.Health, h.WalkSpeed
    end)
    if not okA or not vector(pos) or not finite(hp) or hp <= 0 then
        return nil, "позиция/здоровье не готовы (pcall=" .. tostring(okA) .. ", posType=" .. typeof(pos)
            .. ", hp=" .. tostring(hp) .. ")"
    end
    local stateName = "unknown"
    local okS, st = pcall(function() return h:GetState() end)
    if okS and typeof(st) == "EnumItem" then stateName = st.Name end
    if stateName == "Dead" then return nil, "персонаж мёртв" end
    local readSpeed = finite(walk) and walk > 0 and walk or 16
    return {
        character = ch, humanoid = h, root = r, position = pos,
        health = hp, speed = math.clamp(readSpeed, 4, 24), stateName = stateName,
        rawWalkSpeed = walk,
    }, nil
end

local function readWorld()
    if S.destroyed then return nil, "остановлено" end
    local pl = Players.LocalPlayer
    if not pl then return nil, "нет LocalPlayer" end
    if UserInputService:GetFocusedTextBox() then return nil, "открыт ввод текста" end
    local ok, raw = pcall(function() return pl.Character end)
    local info, rawWhy = nil, "pl.Character=nil"
    if ok and raw ~= nil then info, rawWhy = extractCharacter(raw) end
    S.characterInWorkspace = info ~= nil and descOf(info.character, Workspace) or false
    if not info then
        -- Резерв: некоторые оболочки/респавн оставляют свойство Character устаревшим.
        -- Ищем реальную модель игрока только среди прямых детей Workspace.
        local okKids, kids = pcall(function() return Workspace:GetChildren() end)
        if okKids and type(kids) == "table" then
            for _, node in ipairs(kids) do
                if node ~= raw and isA(node, "Model") then
                    local mine = safeGet(node, "Name") == safeGet(pl, "Name")
                    if not mine then
                        local okP, owner = pcall(function() return Players:GetPlayerFromCharacter(node) end)
                        mine = okP and owner == pl
                    end
                    if mine then
                        local found = extractCharacter(node)
                        if found then info = found; break end
                    end
                end
            end
        end
    end
    if not info then return nil, "pl.Character: " .. tostring(rawWhy) end
    info.player = pl
    S.activeCharacter = info.character
    if parentOf(info.character) ~= Workspace and not S.rawCharNote then
        S.rawCharNote = tostring(info.character) .. " parent=" .. tostring(parentOf(info.character))
        logLine("character accepted with nonstandard parent: " .. S.rawCharNote)
    end
    return info, nil
end

local function stopDrive()
    local h = nil
    local pl = Players.LocalPlayer
    local ch = pl and safeGet(pl, "Character")
    if ch then h = findClass(ch, "Humanoid") end
    if h then
        pcall(function() h:Move(Vector3.new(0, 0, 0), false) end)
        local ch = parentOf(h)
        local r = ch and findFirst(ch, "HumanoidRootPart")
        if r then pcall(function() h:MoveTo(r.Position) end) end
    end
end

-- ============================================================================
-- 5. СКАНИРОВАНИЕ И КЛАССИФИКАЦИЯ
-- ============================================================================
local function pathMatches(prompt, part, root)
    local hasFilter = (#CONFIG.Paths > 0) or (#CONFIG.Tags > 0)
    if not hasFilter then return true, "auto" end
    for _, tag in ipairs(CONFIG.Tags) do
        local ok1, a = pcall(function() return CollectionService:HasTag(prompt, tag) end)
        local ok2, b = pcall(function() return CollectionService:HasTag(part, tag) end)
        local ok3, c = pcall(function() return root ~= nil and CollectionService:HasTag(root, tag) end)
        if (ok1 and a) or (ok2 and b) or (ok3 and c) then return true, "tag" end
    end
    for _, entry in ipairs(CONFIG.Paths) do
        local ok, matched = pcall(function()
            local mode = entry.mode or "descendants"
            local cur, idx = Workspace, 1
            if lower(entry[1]) == "workspace" then idx = 2 end
            for j = idx, #entry do
                local key = entry[j]
                if type(key) ~= "string" then break end
                cur = cur:FindFirstChild(key)
                if not cur then return false end
            end
            if idx > #entry then return false end -- путь должен содержать хотя бы один узел под Workspace
            local container = cur
            if mode == "direct" then
                return prompt.Parent == container
            elseif mode == "children" then
                return prompt.Parent ~= nil and prompt.Parent.Parent == container
            elseif mode == "descendants" or mode == "ancestors" then
                return prompt:IsDescendantOf(container)
            end
            return false
        end)
        if ok and matched then return true, "path" end
    end
    return false, "путь/тег не совпал"
end

local function hasPickupWord(actionText)
    local text = lower(actionText)
    if text == "" then return false end
    for _, word in ipairs(CONFIG.PickupWords) do
        if string.find(text, lower(word), 1, true) then return true end
    end
    return false
end

-- Возвращает физический якорь и владельца prompt. YBA-подобные предметы могут
-- лежать Model -> активный ProximityPrompt (не обязательно прямо в BasePart).
-- Для классификации читаем структуру, но подбираем только штатный активный prompt.
local function resolvePromptHost(prompt)
    local host = parentOf(prompt)
    if not host then return nil, "prompt без Parent" end
    if not descOf(prompt, Workspace) then return nil, "prompt вне Workspace" end
    if isAnyCharacter(host) then return nil, "prompt принадлежит персонажу" end
    local model, cur, guard = nil, host, 0
    while cur and cur ~= Workspace and guard < 40 do
        guard += 1
        if isA(cur, "GuiObject") or isA(cur, "LayerCollector") or isA(cur, "BillboardGui") or isA(cur, "Tool") then
            return nil, "prompt в GUI/Tool, не игровой объект"
        end
        if isA(cur, "Model") and model == nil then model = cur end
        cur = parentOf(cur)
    end
    if isA(host, "BasePart") then
        return { host = host, part = host, root = model or host }
    end
    if model == nil then
        return nil, "Parent не BasePart и prompt не внутри Model"
    end
    -- Якорь — реальная часть модели: PrimaryPart, иначе крупнейшая BasePart.
    local part = safeGet(model, "PrimaryPart")
    if not isA(part, "BasePart") or not descOf(part, model) then
        part = nil
        local bestVolume = -math.huge
        local stack, visited = {}, 0
        stack[#stack + 1] = model
        while #stack > 0 and visited < 160 do
            local node = table.remove(stack)
            visited += 1
            if node ~= prompt then
                local kids = childrenOf(node)
                for i = #kids, 1, -1 do
                    local ch = kids[i]
                    if isA(ch, "BasePart") then
                        local sz = safeGet(ch, "Size")
                        if vector(sz) then
                            local volume = math.abs(sz.X * sz.Y * sz.Z)
                            if finite(volume) and volume > bestVolume then
                                bestVolume, part = volume, ch
                            end
                        end
                    elseif classOf(ch) ~= "ProximityPrompt" and not isA(ch, "GuiBase2d") and not isA(ch, "BillboardGui") then
                        stack[#stack + 1] = ch
                    end
                end
            end
        end
    end
    if not isA(part, "BasePart") or not descOf(part, model) then
        return nil, "в Model нет BasePart-якоря для позиции/взаимодействия"
    end
    return { host = host, part = part, root = model }
end

local function hasYbaPickupShape(prompt, model)
    -- Наблюдавшаяся ранее в логах YBA структура: у живого предмета рядом с
    -- активным prompt есть выключенный исходный prompt с RemoteEvent-потомком.
    -- Это только признак классификации. RemoteEvent отсюда НИКОГДА не вызывается.
    if model == nil then return false end
    local ok, all = pcall(function() return model:GetDescendants() end)
    if not ok or type(all) ~= "table" then return false end
    local checked = 0
    for _, d in ipairs(all) do
        checked += 1
        if checked > 160 then break end
        if d ~= prompt and classOf(d) == "ProximityPrompt" then
            local en, reach = safeGet(d, "Enabled"), safeGet(d, "MaxActivationDistance")
            local originalInactive = en ~= true or not finite(reach) or reach <= 0
            if originalInactive then
                local remote = findFirst(d, "RemoteEvent")
                if isA(remote, "RemoteEvent") then return true end
            end
        end
    end
    return false
end

local function probePrompt(prompt, source)
    -- Возвращает запись или nil, причину и краткую диагностику.
    if not prompt or classOf(prompt) ~= "ProximityPrompt" then return nil, "не ProximityPrompt" end
    local hostInfo, hostWhy = resolvePromptHost(prompt)
    if not hostInfo then
        -- Удалённый/выгруженный объект: закрываем наблюдение, но НЕ считаем собранным.
        if S.seen[prompt] then
            local rec = S.seen[prompt]
            rec.present = false
            rec.available = false
            rec.eligible = false
            rec.reason = hostWhy or "объект вне загруженного игрового мира"
            rec.lastChecked = now()
        end
        return nil, hostWhy or "вне игрового мира / GUI / персонаж"
    end
    local host, root = hostInfo.host, hostInfo.root
    local part = hostInfo.part
    local okP, pos, size = pcall(function() return part.Position, part.Size end)
    if not okP or not vector(pos) then return nil, "нет позиции части" end
    local enabled = safeGet(prompt, "Enabled") == true
    local visible = safeGet(prompt, "Visible")
    if visible == nil then visible = true end
    local maxD = safeGet(prompt, "MaxActivationDistance")
    local hold = safeGet(prompt, "HoldDuration")
    local needsLoS = safeGet(prompt, "RequiresLineOfSight")
    local action = safeGet(prompt, "ActionText") or ""
    local object = safeGet(prompt, "ObjectText") or ""
    local allowed, sourceKind = pathMatches(prompt, part, root)
    local ybaShape = hasYbaPickupShape(prompt, root)
    local confidence, confLabel, reason = 0, "низкая", ""
    local eligible = true
    if not allowed then eligible = false; confidence = 0.15; confLabel = "не выбрана фильтром"; reason = sourceKind
    elseif sourceKind == "path" or sourceKind == "tag" then
        confidence = 0.92; confLabel = "высокая (явный путь/тег)"
        if not CONFIG.AcceptAnyPromptInExplicitPath and CONFIG.RequirePickupAction and not hasPickupWord(action) then
            eligible = false; confidence = 0.45; confLabel = "средняя"; reason = "ActionText не похож на подбор"
        end
    elseif CONFIG.RequirePickupAction and not hasPickupWord(action) then
        if ybaShape then
            confidence = 0.84; confLabel = "повышенная (YBA-структура: активный prompt + выключенный исходный с RemoteEvent)"
        else
            eligible = false; confidence = 0.35; confLabel = "средняя (действие не распознано)"; reason = "ActionText не содержит слова подбора"
        end
    else
        confidence = ybaShape and 0.90 or 0.72
        confLabel = ybaShape and "высокая (YBA-структура + текст подбора)" or "средняя (сигнатура prompt + текст действия)"
    end
    if not enabled then
        eligible = false
        reason = "prompt выключен (Enabled=false)"
        if confidence >= 0.7 then confidence = confidence - 0.35; confLabel = "средняя" end
    elseif not finite(maxD) or maxD <= 0 or maxD > 100 then
        eligible = false; reason = "MaxActivationDistance не подходит"
    elseif not finite(hold) or hold < 0 then
        eligible = false; reason = "HoldDuration не прочитан"
    elseif hold > CONFIG.MaxHoldDuration then
        eligible = false; reason = "HoldDuration длиннее базового лимита скрипта"
    elseif visible == false then
        eligible = false; reason = "prompt скрыт (Visible=false)"
    end
    local rec = S.seen[prompt]
    local t = now()
    if not rec then
        rec = { instance = prompt, firstSeen = t, attempts = 0 }
        S.seen[prompt] = rec
    end
    rec.host = host; rec.root = root; rec.part = part; rec.pos = pos; rec.size = size
    rec.type = "ProximityPrompt/" .. classOf(host)
    rec.anchorType = classOf(part); rec.ybaShape = ybaShape
    rec.name = (type(object) == "string" and object ~= "" and object)
        or tostring(safeGet(host, "Name") or safeGet(part, "Name") or "Prompt")
    rec.actionText = tostring(action); rec.objectText = tostring(object)
    rec.enabled = enabled; rec.visible = visible; rec.hold = hold; rec.maxDistance = maxD
    rec.requiresLineOfSight = needsLoS ~= false
    rec.eligible = eligible; rec.confidence = confidence; rec.confidenceLabel = confLabel
    rec.sourceKind = sourceKind; rec.reason = reason; rec.source = source or rec.source or "scan"
    rec.present = true; rec.lastSeenAt = t; rec.lastChecked = t
    rec.distance = nil -- вычисляется относительно актуального персонажа при чтении
    return rec, reason
end

local partAlive
partAlive = function(part) return part ~= nil and descOf(part, Workspace) end
local function collectCandidates(world)
    local list = {}
    for _, rec in pairs(S.seen) do
        local p = rec.instance
        local ok, valid = pcall(function()
            return rec.eligible == true and rec.present == true and rec.part ~= nil and rec.host ~= nil
                and p.Parent == rec.host and partAlive(rec.part) and partAlive(rec.root)
        end)
        if ok and valid then
            rec.distance = vecDist(world.position, rec.pos)
            list[#list + 1] = rec
        end
    end
    return list
end

-- ============================================================================
-- 6. КЭШ: инкрементальные события + ограниченный начальный обход + локальный refresh
-- ============================================================================
local function queueInspect(prompt, source)
    if typeof(prompt) ~= "Instance" then return end
    if classOf(prompt) ~= "ProximityPrompt" then return end
    if #S.eventQueue >= 512 then table.remove(S.eventQueue, 1) end
    S.eventQueue[#S.eventQueue + 1] = { prompt = prompt, source = source or "event" }
end

local function processEventQueue()
    local n = 0
    while #S.eventQueue > 0 and n < CONFIG.ValidateBatch do
        local item = table.remove(S.eventQueue, 1)
        n += 1
        probePrompt(item.prompt, item.source)
    end
end

local function spatialRefresh(world, force)
    if not force and now() - S.spatialAt < CONFIG.ScanInterval then return end
    S.spatialAt = now()
    local ok, parts = pcall(function()
        local params = OverlapParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { world.character }
        params.RespectCanCollide = true
        return Workspace:GetPartBoundsInRadius(world.position, CONFIG.ScanRadius, params)
    end)
    if not ok or type(parts) ~= "table" then
        S.spatialFailed = true
        return
    end
    S.spatialFailed = false
    local count = 0
    for _, part in ipairs(parts) do
        if count >= CONFIG.SpatialPartCap then break end
        local ps = childrenOf(part)
        if #ps > 24 then ps = limitedChildren(part, 24) end
        for _, ch in ipairs(ps) do
            if classOf(ch) == "ProximityPrompt" then
                count += 1
                probePrompt(ch, "spatial")
            end
        end
    end
end

local function indexStep(world)
    -- Один ограниченный по времени проход по уже загруженному Workspace. Не каждый кадр.
    if S.indexDone then return end
    local startT = now()
    local budget = CONFIG.ScanBudgetMs / 1000
    if #S.indexStack == 0 then
        S.indexStack[#S.indexStack + 1] = { node = Workspace, children = childrenOf(Workspace), index = 1 }
    end
    while #S.indexStack > 0 and (now() - startT) < budget do
        local top = S.indexStack[#S.indexStack]
        local ch = top.children[top.index]
        if ch == nil then
            table.remove(S.indexStack)
        else
            top.index += 1
            S.indexVisited += 1
            if S.indexVisited > CONFIG.MaxIndexNodes then
                S.indexTruncated = true; S.indexDone = true; S.indexStack = {}
                logLine("index truncated at " .. tostring(CONFIG.MaxIndexNodes))
                break
            end
            if classOf(ch) == "ProximityPrompt" then
                probePrompt(ch, "index")
            elseif classOf(ch) ~= "Camera" and classOf(ch) ~= "Terrain" then
                local kids = childrenOf(ch)
                if #kids > 0 then
                    S.indexStack[#S.indexStack + 1] = { node = ch, children = kids, index = 1 }
                end
            end
        end
    end
    if #S.indexStack == 0 then S.indexDone = true end
end

local function validatePromptAlive(rec)
    local p = rec.instance
    local host, root, part = rec.host, rec.root, rec.part
    local ok, present = pcall(function()
        return p ~= nil and host ~= nil and root ~= nil and part ~= nil and p.Parent == host
            and root:IsDescendantOf(Workspace) and part:IsDescendantOf(root)
            and p:IsDescendantOf(host) and part:IsDescendantOf(Workspace)
    end)
    if not ok or not present then
        if rec.present then
            rec.wasPresent = true
            rec.removedObservedAt = now()
        end
        rec.present = false; rec.available = false; rec.eligible = false
        rec.reason = "Instance отсутствует в Workspace (удалён/выгружен/перестриминг)"
        rec.lastChecked = now()
        return false
    end
    return probePrompt(p, "validate") ~= nil
end

local function maintenance(world)
    processEventQueue()
    local t = now()
    local keys = {}
    for p in pairs(S.seen) do keys[#keys + 1] = p end
    if #keys > 0 then
        for _ = 1, math.min(CONFIG.ValidateBatch, #keys) do
            S.validateCursor = (S.validateCursor or 0) + 1
            if S.validateCursor > #keys then S.validateCursor = 1 end
            local p = keys[S.validateCursor]
            local rec = p and S.seen[p]
            if rec then validatePromptAlive(rec) end
        end
    end
    if #S.seen > CONFIG.MaxTracked then
        -- Удаляем только самые старые неподтверждённые записи, не меняя Instance-ключи.
        local oldest, oldT = nil, math.huge
        for p, rec in pairs(S.seen) do
            if not rec.present and rec.lastChecked < oldT then oldest, oldT = p, rec.lastChecked end
        end
        if oldest and #S.seen > CONFIG.MaxTracked + 32 then S.seen[oldest] = nil end
    end
    if world then
        spatialRefresh(world, false)
        indexStep(world)
    end
end

-- ============================================================================
-- 7. ОПИСАНИЕ ЦЕЛЕЙ И ДИАГНОСТИКА (доступно из UI и тестов)
-- ============================================================================
local function describeTargets(world)
    local out = {}
    for _, rec in pairs(S.seen) do
        out[#out + 1] = {
            instance = rec.instance, type = rec.type, name = rec.name,
            host = rec.host, root = rec.root, anchor = rec.part, anchorType = rec.anchorType,
            ybaShape = rec.ybaShape == true,
            position = rec.pos, distance = world and vecDist(world.position, rec.pos) or nil,
            eligible = rec.eligible and rec.present == true, reason = rec.reason, present = rec.present,
            confidence = rec.confidence, confidenceLabel = rec.confidenceLabel,
            lastSeenAt = rec.lastSeenAt, lastSeenAgo = now() - (rec.lastSeenAt or now()),
            actionText = rec.actionText, objectText = rec.objectText,
        }
    end
    return out
end

-- Диагностический зонд по ранее наблюдавшейся в локальных логах ветке YBA.
-- Ничего не изменяет и не вызывает remote; нужен только чтобы отличить
-- «предмет без активного prompt» от «prompt есть, но отсеян классификатором».
local function probeItemFolder()
    local base = findFirst(Workspace, "Item_Spawns")
    print("[PROBE] Item_Spawns=" .. tostring(base ~= nil))
    if not base then return end
    local items = findFirst(base, "Items")
    print("[PROBE] Item_Spawns.Items=" .. tostring(items ~= nil) .. " baseChildren=" .. tostring(#childrenOf(base)))
    if not items then
        for _, ch in ipairs(childrenOf(base)) do
            if #childrenOf(ch) <= 5 then print("[PROBE] baseChild " .. classOf(ch) .. " name=" .. tostring(safeGet(ch, "Name"))) end
        end
        return
    end
    local list = childrenOf(items)
    print("[PROBE] Items children=" .. tostring(#list))
    for i = 1, math.min(#list, 20) do
        local node = list[i]
        local pos = nil
        if isA(node, "BasePart") then pos = safeGet(node, "Position") end
        local primary = safeGet(node, "PrimaryPart")
        if not pos and isA(primary, "BasePart") then pos = safeGet(primary, "Position") end
        if not pos then
            local okPv, cf = pcall(function() return node:GetPivot() end)
            if okPv and cf then pos = safeGet(cf, "Position") end
        end
        print(string.format("[PROBE] ITEM %d class=%s name=%s pos=%s", i, classOf(node), tostring(safeGet(node, "Name")), tostring(pos)))
        local okD, desc = pcall(function() return node:GetDescendants() end)
        if okD and type(desc) == "table" then
            local parts, active, inactive, remotes, clicks, guis = 0, 0, 0, 0, 0, 0
            for _, d in ipairs(desc) do
                local c = classOf(d)
                if isA(d, "BasePart") then parts += 1 end
                if c == "RemoteEvent" or c == "RemoteFunction" or c == "UnreliableRemoteEvent" then remotes += 1 end
                if c == "ClickDetector" then clicks += 1 end
                if isA(d, "GuiObject") or c == "BillboardGui" or c == "SurfaceGui" then guis += 1 end
                if c == "ProximityPrompt" then
                    local en = safeGet(d, "Enabled") == true and (safeGet(d, "MaxActivationDistance") or 0) > 0
                    if en then active += 1 else inactive += 1 end
                    print(string.format("[PROBE]   prompt name=%s parent=%s/%s Enabled=%s Visible=%s maxD=%s hold=%s Action=%q Object=%q RemoteChild=%s",
                        tostring(safeGet(d, "Name")), classOf(parentOf(d)), tostring(safeGet(parentOf(d), "Name")),
                        tostring(safeGet(d, "Enabled")), tostring(safeGet(d, "Visible")), tostring(safeGet(d, "MaxActivationDistance")),
                        tostring(safeGet(d, "HoldDuration")), tostring(safeGet(d, "ActionText")), tostring(safeGet(d, "ObjectText")),
                        tostring(findFirst(d, "RemoteEvent") ~= nil)))
                end
            end
            print(string.format("[PROBE]   summary parts=%d promptsActive=%d promptsInactive=%d remotes=%d clicks=%d guiLike=%d",
                parts, active, inactive, remotes, clicks, guis))
        else
            print("[PROBE]   descendants unavailable: " .. tostring(desc))
        end
    end
end

local function diagnosticLog()
    local world, worldWhy = readWorld()
    local lines = {}
    local function add(s) lines[#lines + 1] = s end
    add("=== YBA Item Scout diagnostics ===")
    add("t=" .. fmt(now()) .. " running=" .. tostring(S.running) .. " api=" .. tostring(API.fire ~= nil))
    add("travelMode=" .. tostring(CONFIG.TravelMode) .. " teleports=" .. tostring(C.teleportCount or 0)
        .. " holdActive=" .. tostring(S.teleportHold ~= nil))
    add("sellEnabled=" .. tostring(CONFIG.Sell.Enabled) .. " salesCompleted=" .. tostring(C.salesCompleted or 0)
        .. " itemsSold=" .. tostring(C.itemsSold or 0) .. " moneyGained=" .. tostring(C.moneyGained or 0)
        .. " salesFailed=" .. tostring(C.salesFailed or 0))
    add("autoStartEnabled=" .. tostring(CONFIG.AutoStart.Enabled) .. " autoArmed=" .. tostring(S.autoArmed)
        .. " startedByAuto=" .. tostring(S.autoStartedByAuto) .. " autoPlayEnabled=" .. tostring(CONFIG.AutoPlay.Enabled)
        .. " menuActive=" .. tostring(S.autoMenuActive) .. " menuAttempts=" .. tostring(S.autoMenuAttempts or 0)
        .. " attemptsTotal=" .. tostring(S.autoAttemptsTotal or 0)
        .. " lastAutoMethod=" .. tostring(S.autoLastMethod))
    local accountNow = Buyer and Buyer.refresh(true) or nil
    add("account money=" .. tostring(accountNow and accountNow.money) .. " luckyArrows=" .. tostring(accountNow and accountNow.lucky)
        .. " mysteriousArrows=" .. tostring(accountNow and accountNow.mysterious)
        .. " luckyBought=" .. tostring(C.luckyBought or 0) .. " luckySpent=" .. tostring(C.luckySpent or 0)
        .. " luckyBuyFailures=" .. tostring(C.luckyBuyFailures or 0))
    add("autoBuyLucky enabled=" .. tostring(CONFIG.AutoBuyLucky.Enabled) .. " price=" .. tostring(CONFIG.AutoBuyLucky.Price)
        .. " triggerInventory=" .. tostring(CONFIG.AutoBuyLucky.TriggerInventory) .. " maxInventory=" .. tostring(CONFIG.AutoBuyLucky.MaxInventory)
        .. " goal=" .. tostring(CONFIG.AutoBuyLucky.GoalMoney) .. " inProgress=" .. tostring(S.buyInProgress)
        .. " lastError=" .. tostring(S.lastBuyError))
    local invParts = {}
    for itemName, _ in pairs(CONFIG.Sell.Caps) do invParts[#invParts + 1] = itemName .. "=" .. tostring(sellCountTools(itemName)) end
    table.sort(invParts)
    add("inventoryTools " .. table.concat(invParts, " ") .. " money=" .. tostring(sellReadMoney()))
    add("fireproximityprompt=" .. tostring(type(API.fire) == "function"))
    add("indexVisited=" .. tostring(S.indexVisited) .. " indexDone=" .. tostring(S.indexDone)
        .. " spatialFailed=" .. tostring(S.spatialFailed == true))
    do
        local activeBad, knownBad = 0, 0
        for _, entry in pairs(S.badSpots or {}) do
            knownBad += 1
            if now() < (tonumber(entry.untilT) or 0) then activeBad += 1 end
        end
        add("routing smartEnabled=" .. tostring(CONFIG.Routing and CONFIG.Routing.Enabled == true)
            .. " activeBadSpots=" .. tostring(activeBad) .. " knownBadSpots=" .. tostring(knownBad)
            .. " marked=" .. tostring(C.badSpotsMarked or 0) .. " preflightRejected=" .. tostring(C.routeRejected or 0)
            .. " arrivalMisses=" .. tostring(C.teleportMisses or 0) .. " routesAvoided=" .. tostring(C.routesAvoided or 0))
    end
    if world then
        add("world=ready playerPos=" .. tostring(world.position) .. " walkSpeed=" .. tostring(world.rawWalkSpeed)
            .. " state=" .. tostring(world.stateName) .. " characterInWorkspace=" .. tostring(S.characterInWorkspace == true)
            .. " character=" .. tostring(world.character))
        if S.rawCharNote then add("characterNote=" .. tostring(S.rawCharNote)) end
    else
        add("world=NOT READY reason=" .. tostring(worldWhy))
    end
    add("workspaceChildren=" .. tostring(#childrenOf(Workspace)))
    local total, eligible, enabled, withAction = 0, 0, 0, 0
    local rows = {}
    for _, rec in pairs(S.seen) do
        total += 1
        if rec.present then enabled += (rec.enabled and 1 or 0) end
        if rec.eligible and rec.present then eligible += 1 end
        if rec.actionText and rec.actionText ~= "" then withAction += 1 end
        rows[#rows + 1] = rec
    end
    table.sort(rows, function(a, b)
        return vecDist(world and world.position or Vector3.new(), a.pos) < vecDist(world and world.position or Vector3.new(), b.pos)
    end)
    add(string.format("prompts tracked=%d enabled=%d eligible=%d withActionText=%d", total, enabled, eligible, withAction))
    for i = 1, math.min(#rows, 18) do
        local r = rows[i]
        local d = world and vecDist(world.position, r.pos) or -1
        local ancestry = {}
        local cur, guard = parentOf(r.instance), 0
        while cur and cur ~= Workspace and guard < 6 do ancestry[#ancestry + 1] = tostring(safeGet(cur, "Name")); cur = parentOf(cur); guard += 1 end
        add(string.format("%s (якорь %s) | %s | %s | dist=%.1f | reach=%s hold=%s En=%s Vis=%s | eligible=%s | ybaShape=%s | action=%q object=%q | %s | parents=%s",
            r.type or "?", r.anchorType or "?", r.name or "?", r.confidenceLabel or "?", d, tostring(r.maxDistance),
            tostring(r.hold), tostring(r.enabled), tostring(r.visible), tostring(r.eligible),
            tostring(r.ybaShape == true), r.actionText or "", r.objectText or "", tostring(r.reason or ""), table.concat(ancestry, "/")))
    end
    local text = table.concat(lines, "\n")
    -- Отдельные print: длинный многострочный вывод Delta обрезает в logcat.
    for _, line in ipairs(lines) do print("[DIAG] " .. line) end
    pcall(probeItemFolder)
    logLine("diagnostic sorted prompts=" .. tostring(total) .. " eligible=" .. tostring(eligible) .. " enabled=" .. tostring(enabled))
    return text
end

-- ============================================================================
-- 8. ПРОВЕРКА ГОТОВНОСТИ К ЗАЯВКЕ (чистые предикаты + Roblox проверки)
-- ============================================================================
local function validPromptInstance(rec)
    if not rec or not rec.instance or not rec.part or not rec.host or not rec.root then return false, "нет записи" end
    if not descOf(rec.instance, Workspace) or not descOf(rec.part, Workspace) or not descOf(rec.root, Workspace) then
        return false, "Instance вне Workspace"
    end
    if parentOf(rec.instance) ~= rec.host then return false, "prompt перемещён" end
    if not descOf(rec.instance, rec.host) or not descOf(rec.part, rec.root) then return false, "prompt/якорь вне исходной Model" end
    if classOf(rec.instance) ~= "ProximityPrompt" then return false, "не ProximityPrompt" end
    if isAnyCharacter(rec.root) or isAnyCharacter(rec.part) then return false, "объект принадлежит персонажу" end
    return true, ""
end

local function promptConfigCheck(rec)
    local p = rec.instance
    if safeGet(p, "Enabled") ~= true then return false, "prompt выключен" end
    if safeGet(p, "Visible") == false then return false, "prompt скрыт" end
    local maxD = safeGet(p, "MaxActivationDistance")
    if not finite(maxD) or maxD <= 0 or maxD > 100 then return false, "нет корректной MaxActivationDistance" end
    local hold = safeGet(p, "HoldDuration")
    if not finite(hold) or hold < 0 then return false, "нет корректного HoldDuration" end
    if hold > CONFIG.MaxHoldDuration then return false, "HoldDuration выше поддерживаемого" end
    if parentOf(p) ~= rec.host then return false, "Parent prompt изменился" end
    return true, maxD, hold
end

local function hasLineOfSight(world, rec)
    local from = world.position
    local to = rec.pos
    if not vector(from) or not vector(to) then return false end
    local ok, hit = pcall(function()
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { world.character, rec.root or rec.part }
        return Workspace:Raycast(from, to - from, params)
    end)
    if not ok then return false end
    if hit == nil then return true end
    return false
end

-- Проверка «здесь и сейчас» перед вызовом. Никакого вызова сама не делает.
local function pickupReady(rec, world, requireHeld)
    local ok, why = validPromptInstance(rec)
    if not ok then return false, why end
    local ok2, maxD, hold = promptConfigCheck(rec)
    if not ok2 then return false, maxD end
    local pos
    local okPos, val = pcall(function() return rec.part.Position end)
    if okPos then pos = val end
    if not vector(pos) then return false, "позиция невалидна" end
    rec.pos = pos
    local d = vecDist(world.position, pos)
    if not finite(d) then return false, "дистанция невалидна" end
    local horiz = flatDist(world.position, pos)
    local dy = math.abs(world.position.Y - pos.Y)
    if dy > CONFIG.MaxVerticalDiff then return false, "слишком большая разница по высоте" end
    if d > maxD - CONFIG.RangeMargin then return false, "вне безопасной дистанции prompt" end
    if horiz > maxD - CONFIG.RangeMargin then return false, "горизонтально вне дистанции prompt" end
    if requireHeld ~= false and safeGet(rec.instance, "RequiresLineOfSight") ~= false then
        if not hasLineOfSight(world, rec) then return false, "стена перекрывает прямую видимость" end
    end
    if CONFIG.RequireFloor then
        local okF, floorHit = pcall(function()
            local params = RaycastParams.new()
            params.FilterType = Enum.RaycastFilterType.Exclude
            params.FilterDescendantsInstances = { world.character, rec.root or rec.part }
            return Workspace:Raycast(world.position, Vector3.new(0, -CONFIG.FloorCheckDepth, 0), params)
        end)
        if not okF or floorHit == nil then return false, "под персонажем не видно пола (стриминг/обрыв)" end
    end
    if requireHeld then
        -- Не заявляем о готовности, пока персонаж в воздухе/падает.
        if world.stateName ~= "Running" and world.stateName ~= "Landed" then
            return false, "ждём устойчивую опору"
        end
    end
    return true, { maxD = maxD, hold = hold, distance = d }
end

-- Заглушка, чтобы читаемые ссылки выше были явно определены до следующей части.
-- partAlive уже определён перед collectCandidates.

-- ============================================================================
-- 9. ПЛАНИРОВЩИК ТЕМПА: единая часовая линия, скользящее окно, адаптация
-- ============================================================================
local Rate = {}
function Rate.prune(t)
    local kept = {}
    for _, ts in ipairs(C.sentTimes) do
        if t - ts < CONFIG.WindowSeconds then kept[#kept + 1] = ts end
    end
    C.sentTimes = kept
end
function Rate.effectiveCount()
    return math.max(1, CONFIG.WindowCount - C.level)
end
function Rate.gap()
    return CONFIG.MinGap * (1 + CONFIG.AdaptiveGapFactor * C.level)
end
function Rate.nextAllowed(t)
    Rate.prune(t)
    local gap = Rate.gap()
    local earliest = C.lastSentAt and (C.lastSentAt + gap) or t
    local n = Rate.effectiveCount()
    if #C.sentTimes >= n then
        earliest = math.max(earliest, C.sentTimes[#C.sentTimes - n + 1] + CONFIG.WindowSeconds)
    end
    return math.max(t, earliest)
end
function Rate.record(t)
    C.lastSentAt = t
    C.sentTimes[#C.sentTimes + 1] = t
    Rate.prune(t)
end
function Rate.onConfirm()
    C.level = math.max(0, C.level - math.max(1, math.floor(CONFIG.RateConfirmStep or 1)))
end
function Rate.onFailure(kind)
    C.lastFailureAt = now()
    if kind ~= "unavailable" and kind ~= "precheck" then
        C.level = math.min(CONFIG.AdaptiveMaxLevel, C.level + 1)
    end
end
function Rate.withinWindow(t)
    Rate.prune(t)
    return #C.sentTimes <= CONFIG.WindowCount
end

-- ============================================================================
-- 9b. ДОСТАВКА К ЦЕЛИ. Экспериментальный порт механики из файла пользователя 123:
-- CFrame + временный Anchored + повтор CFrame на RenderStepped. Это телепорт,
-- а не штатная физика; античит-риск не устранён. Режим "Walk" его не использует.
-- ============================================================================
local function stopTeleportHold(reason)
    local hold = S.teleportHold
    if not hold then return end
    S.teleportHold = nil
    hold.done = true
    if hold.conn then pcall(function() hold.conn:Disconnect() end) end
    local hrp = hold.hrp
    if hrp and parentOf(hrp) ~= nil then
        if type(hold.originalAnchored) == "boolean" then
            pcall(function() hrp.Anchored = hold.originalAnchored end)
        end
        if type(hold.originalCanCollide) == "boolean" then
            pcall(function() hrp.CanCollide = hold.originalCanCollide end)
        end
    end
    local hum = hold.humanoid
    if hum and parentOf(hum) ~= nil then
        if type(hold.originalSit) == "boolean" then pcall(function() hum.Sit = hold.originalSit end) end
        if type(hold.originalPlatformStand) == "boolean" then
            pcall(function() hum.PlatformStand = hold.originalPlatformStand end)
        end
    end
    for _, item in ipairs(hold.movers or {}) do
        if item.object and parentOf(item.object) ~= nil and type(item.enabled) == "boolean" then
            pcall(function() item.object.Enabled = item.enabled end)
        end
    end
    if hold.reason then
        logLine("teleport hold released: " .. tostring(hold.reason) .. " item=" .. tostring(hold.label))
    end
end

local function teleportFloorHeight(pos, character)
    local ok, y = pcall(function()
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { character }
        pcall(function() params.RespectCanCollide = true end)
        pcall(function() params.IgnoreWater = true end)
        local hit = Workspace:Raycast(pos + Vector3.new(0, 14, 0), Vector3.new(0, -CONFIG.Teleport.FloorCheckDepth, 0), params)
        if not hit then
            hit = Workspace:Raycast(Vector3.new(pos.X, CONFIG.Teleport.FallbackRayTopY, pos.Z),
                Vector3.new(0, -CONFIG.Teleport.FallbackRayDepth, 0), params)
        end
        if hit and vector(hit.Position) then return hit.Position.Y end
        return nil
    end)
    if ok and finite(y) then return y end
    return nil
end

local function teleportBudgetWait(t)
    local T = CONFIG.Teleport
    C.teleportTimes = C.teleportTimes or {}
    local kept = {}
    for _, ts in ipairs(C.teleportTimes) do
        if t - ts < T.RateWindow then kept[#kept + 1] = ts end
    end
    C.teleportTimes = kept
    local limit = math.max(1, math.floor(T.MaxPerMinute))
    if #kept >= limit then return kept[#kept - limit + 1] + T.RateWindow - t, #kept end
    return 0, #kept
end

local function flightPose(hrp, pose)
    pcall(function()
        hrp.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
        hrp.AssemblyAngularVelocity = Vector3.new(0, 0, 0)
        hrp.CFrame = pose
    end)
end

local function flightStillOurs(gen, hold, character, serial)
    if hold.done or not aliveGen(gen) or serial ~= S.charSerial then return false end
    local pl = Players.LocalPlayer
    local cc = pl and safeGet(pl, "Character")
    if (cc ~= nil and cc ~= character) or (S.activeCharacter ~= nil and S.activeCharacter ~= character) then return false end
    local hrp = hold.hrp
    return parentOf(hrp) ~= nil and descOf(hrp, Workspace)
end

-- v4.6: память о площадках, куда телепорт физически не доставляет.
-- Это только клиентская эвристика выбора цели: никаких новых запросов к серверу,
-- никакого изменения скорости полёта/удержания и никаких обходов ограничений.
local Routing = {}
function Routing.spotKey(pos)
    local cell = math.max(1.0, tonumber(CONFIG.Routing.BadSpotGrid) or 3.0)
    return string.format("%d:%d:%d",
        math.floor(pos.X / cell + 0.5),
        math.floor(pos.Y / cell + 0.5),
        math.floor(pos.Z / cell + 0.5))
end
function Routing.isBad(rec, t)
    if not CONFIG.Routing.Enabled or rec == nil or rec.isPatrol or not vector(rec.pos) then return false, nil end
    S.badSpots = S.badSpots or {}
    local entry = S.badSpots[Routing.spotKey(rec.pos)]
    if entry and (t or now()) < entry.untilT then return true, entry end
    return false, entry
end
function Routing.markBad(rec, reason, kind, t)
    if not CONFIG.Routing.Enabled or rec == nil or rec.isPatrol or not vector(rec.pos) then return nil end
    S.badSpots = S.badSpots or {}
    local ts = t or now()
    local key = Routing.spotKey(rec.pos)
    local old = S.badSpots[key]
    local strikes = (old and old.strikes or 0) + 1
    local base = math.max(1.0, tonumber(CONFIG.Routing.BadSpotCooldown) or 300.0)
    local limit = math.max(base, tonumber(CONFIG.Routing.BadSpotMaxCooldown) or 1800.0)
    local cooldown = math.min(limit, base * (2 ^ math.min(strikes - 1, 8)))
    local entry = {
        key = key, untilT = ts + cooldown, cooldown = cooldown, strikes = strikes,
        reason = tostring(reason or "landing miss"), kind = tostring(kind or "miss"),
        name = tostring(rec.name or "?"), pos = rec.pos,
        firstAt = old and old.firstAt or ts, lastAt = ts,
    }
    S.badSpots[key] = entry
    C.badSpotsMarked = (C.badSpotsMarked or 0) + 1
    logLine(string.format("ROUTING bad spot key=%s kind=%s name=%s strikes=%d cooldown=%.0fs reason=%s",
        key, entry.kind, entry.name, strikes, cooldown, entry.reason))
    return entry
end
function Routing.stats(t)
    local ts = t or now()
    local active, badPermanent = 0, 0
    S.badSpots = S.badSpots or {}
    for _, entry in pairs(S.badSpots) do
        if ts < entry.untilT then active += 1 end
        badPermanent += 1
    end
    return {
        enabled = CONFIG.Routing.Enabled == true,
        activeBadSpots = active, knownBadSpots = badPermanent,
        badSpotsMarked = C.badSpotsMarked or 0,
        preflightRejected = C.routeRejected or 0,
        arrivalMisses = C.teleportMisses or 0,
        routesAvoided = C.routesAvoided or 0,
    }
end

-- Перенос из work: instant / hops / steps. В steps не делаем один огромный
-- финальный прыжок после исчерпания бюджета: продолжаем идти шагами до остатка.
local function flyToward(gen, hold, character, serial, from, dest, rotation, attempt)
    local T = CONFIG.Teleport
    local hrp = hold.hrp
    local target = hold.target
    local mode = tostring(T.TPMode or "steps")
    if mode == "auto" then mode = "steps" end
    if attempt > 1 and mode == "instant" then mode = "steps" end
    if mode ~= "steps" and mode ~= "hops" and mode ~= "instant" then mode = "steps" end
    if mode == "instant" then
        flightPose(hrp, target)
        return true, mode
    end
    local total = vecDist(from, dest)
    if mode == "hops" then
        local hop = math.max(50.0, tonumber(T.HopSize) or 350.0)
        local hops = math.clamp(math.ceil(total / hop), 1, 20)
        local delay = math.max(0, tonumber(T.HopDelay) or 0.04)
        for i = 1, hops do
            if not flightStillOurs(gen, hold, character, serial) then return false, mode end
            local alpha = i / hops
            local p = from + (dest - from) * alpha
            flightPose(hrp, CFrame.new(p) * rotation)
            if i < hops and delay > 0 then task.wait(delay) end
        end
        flightPose(hrp, target)
        return true, mode
    end
    -- steps
    local base = math.max(8.0, tonumber(T.StepSize) or 50.0)
    local step = base
    if attempt > 1 then step = math.max(8.0, base / attempt) end
    if total <= step * 1.5 then
        flightPose(hrp, target)
        return true, mode
    end
    local steps = math.clamp(math.ceil(total / step), 2, 400)
    local delay = math.max(0, tonumber(T.StepDelay) or 0.05)
    local budget = tonumber(T.MaxFlightTime) or 4.0
    local started = now()
    if T.DisableCollisionDuringFlight then pcall(function() hrp.CanCollide = false end) end
    for i = 1, steps do
        if not flightStillOurs(gen, hold, character, serial) then return false, mode end
        local p = from + (dest - from) * (i / steps)
        flightPose(hrp, CFrame.new(p) * rotation)
        if now() - started > budget then break end
        if i < steps and delay > 0 then task.wait(delay) end
    end
    local guard = 0
    while guard < 200 do
        if not flightStillOurs(gen, hold, character, serial) then return false, mode end
        local current = safeGet(hrp, "Position")
        if not vector(current) then return false, mode end
        local remaining = vecDist(current, dest)
        if remaining <= step * 1.2 then break end
        guard += 1
        local p = current + (dest - current) * math.min(1, step / remaining)
        flightPose(hrp, CFrame.new(p) * rotation)
        if delay > 0 then task.wait(delay) end
    end
    if not flightStillOurs(gen, hold, character, serial) then return false, mode end
    flightPose(hrp, target)
    return true, mode
end

local function teleportToPoint(gen, rec, world, serial)
    local T = CONFIG.Teleport
    local character = world.character
    local label = tostring(rec.name or "?")
    local lastWhy = "телепорт не выполнен"
    local raiseY = 0.0 -- поднимаем только после реального провала, не после горизонтального отката
    for attempt = 1, math.max(1, math.floor(T.MaxSettleRetry)) do
        -- Собственный лимит частоты: отправленная попытка переноса расходует окно.
        while aliveGen(gen) do
            local waitFor = teleportBudgetWait(now())
            if waitFor <= 0 then break end
            setStatus("Телепорт: пауза частоты", fmt(waitFor) .. " с (собственный лимит, не лимит YBA)")
            task.wait(0.08)
        end
        if not aliveGen(gen) then return "stale", "generation" end
        local w, whyWorld = readWorld()
        if not w or w.character ~= character or serial ~= S.charSerial then return "respawn", whyWorld or "персонаж сменился" end
        world = w
        if not vector(rec.pos) then return "unreachable", "невалидная позиция цели" end
        if not rec.isPatrol then
            local okInst, whyInst = validPromptInstance(rec)
            if not okInst then return "lost", whyInst end
            local okCfg, whyCfg = promptConfigCheck(rec)
            if not okCfg then return "lost", whyCfg end
        end
        local hrp, hum = world.root, world.humanoid
        local point = rec.pos
        local dist = vecDist(world.position, point)
        if T.RequestStream and dist > T.RequestStreamMinDist then
            local okR = pcall(function() Workspace:RequestStreamAroundAsync(point) end)
            if okR then task.wait(0.15) end
            if not aliveGen(gen) then return "stale", "generation" end
            w = readWorld()
            if not w or w.character ~= character or serial ~= S.charSerial then return "respawn", "персонаж сменился" end
            world = w; hrp, hum = w.root, w.humanoid
        end
        local floorY = teleportFloorHeight(point, character)
        if not floorY then
            task.wait(0.35)
            if not aliveGen(gen) then return "stale", "generation" end
            w = readWorld()
            if not w or w.character ~= character or serial ~= S.charSerial then return "respawn", "персонаж сменился" end
            world = w; hrp, hum = w.root, w.humanoid
            floorY = teleportFloorHeight(point, character)
        end
        if not floorY then
            lastWhy = "под точкой не найден пол (стриминг/обрыв)"
            setStatus("Телепорт отменён: нет пола", lastWhy)
            break
        end
        local landingY = floorY + T.LiftHeight + raiseY
        if CONFIG.Routing.Enabled and not rec.isPatrol then
            local gap = math.abs(landingY - raiseY - rec.pos.Y)
            local limitGap = tonumber(CONFIG.Routing.MaxLandingVerticalGap) or 6.0
            if gap > limitGap then
                C.routeRejected = (C.routeRejected or 0) + 1
                local why = string.format("площадка Y=%.1f далеко от предмета Y=%.1f (разница %.1f studs)",
                    floorY + T.LiftHeight, rec.pos.Y, gap)
                Routing.markBad(rec, why, "preflight", now())
                logLine(string.format("ROUTING preflight reject item=%s %s; телепорт не расходуется", tostring(rec.name), why))
                setStatus("Маршрут: площадка мимо цели, пропускаю", why)
                return "unreachable", why
            end
        end
        local dest = Vector3.new(point.X, landingY, point.Z)
        local okRot, rotation = pcall(function() return hrp.CFrame.Rotation end)
        if not okRot then rotation = nil end
        local okTarget, target = pcall(function()
            if rotation then return CFrame.new(dest) * rotation end
            return CFrame.new(dest)
        end)
        if not okTarget or target == nil then return "unreachable", "CFrame недоступен: " .. tostring(target) end
        local hold = {
            hrp = hrp, humanoid = hum, target = target, done = false, label = label,
            originalAnchored = safeGet(hrp, "Anchored"),
            originalCanCollide = safeGet(hrp, "CanCollide"),
            originalSit = safeGet(hum, "Sit"),
            originalPlatformStand = safeGet(hum, "PlatformStand"),
            movers = {},
        }
        S.teleportHold = hold
        C.teleportCount = (C.teleportCount or 0) + 1
        local actionT = now()
        C.teleportTimes[#C.teleportTimes + 1] = actionT
        if T.AnchorDuringTeleport then pcall(function() hrp.Anchored = true end) end
        if T.DisableBodyMovers then
            for _, obj in ipairs(childrenOf(hrp)) do
                if isA(obj, "BodyMover") then
                    local enabled = safeGet(obj, "Enabled")
                    if type(enabled) == "boolean" and pcall(function() obj.Enabled = false end) then
                        hold.movers[#hold.movers + 1] = { object = obj, enabled = enabled }
                    end
                end
            end
        end
        pcall(function() hum.Sit = false end)
        pcall(function() hum.PlatformStand = false end)
        local startPos = safeGet(hrp, "Position")
        if not vector(startPos) then
            stopTeleportHold("invalid start")
            return "unreachable", "не удалось прочитать позицию HRP"
        end
        local okFly, flyMode = flyToward(gen, hold, character, serial, startPos, dest, rotation, attempt)
        if not okFly then
            local wasCancelled = hold.done
            stopTeleportHold("flight aborted")
            if not aliveGen(gen) then return "stale", "generation" end
            if wasCancelled or serial ~= S.charSerial then return "respawn", "перенос отменён/персонаж сменился" end
            return "respawn", "HRP потерян во время полёта"
        end
        local okConn, conn = pcall(function()
            return RunService.RenderStepped:Connect(function()
                if hold.done or not aliveGen(gen) then return end
                if parentOf(hrp) == nil or not descOf(hrp, Workspace) then return end
                pcall(function()
                    hrp.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
                    hrp.AssemblyAngularVelocity = Vector3.new(0, 0, 0)
                    hrp.CFrame = target
                end)
            end)
        end)
        if okConn then hold.conn = conn end
        local holdTime = T.HoldDuration + (attempt - 1) * 0.35
        logLine(string.format("teleport #%d [%s] -> %s point=%s dest=%s hold=%.2f attempt=%d",
            C.teleportCount, tostring(flyMode), label, tostring(point), tostring(dest), holdTime, attempt))
        if T.Debug then
            print(string.format("[YBA-TELEPORT] #%d [%s] -> %s dest=%s", C.teleportCount, tostring(flyMode), label, tostring(dest)))
        end
        setStatus("Перенос к «" .. label .. "»", string.format("%s; цель %.1f studs; удержание %.2f с", tostring(flyMode), dist, holdTime))
        local started = now()
        local characterLost = false
        while aliveGen(gen) and not hold.done and now() - started < holdTime do
            task.wait(0.025)
            local pl = Players.LocalPlayer
            local cc = pl and safeGet(pl, "Character")
            if (cc ~= nil and cc ~= character) or (S.activeCharacter ~= nil and S.activeCharacter ~= character) then
                characterLost = true
                break
            end
        end
        local cancelled = (not aliveGen(gen)) or serial ~= S.charSerial or characterLost or hold.done
        stopTeleportHold("normal")
        if cancelled then
            if not aliveGen(gen) then return "stale", "generation" end
            return "respawn", "персонаж сменился во время удержания"
        end
        -- Ждём приземления после снятия Anchored. Никаких дополнительных CFrame здесь нет.
        local settleStart = now()
        local fell = false
        local stable = false
        while aliveGen(gen) and now() - settleStart < T.SettleTimeout do
            local ww, settleWhy = readWorld()
            if not ww or ww.character ~= character or serial ~= S.charSerial then return "respawn", settleWhy or "персонаж сменился" end
            local y = ww.position.Y
            if y < -300 or dest.Y - y > 60 then fell = true; break end
            if ww.stateName == "Running" or ww.stateName == "Landed" then stable = true; break end
            task.wait(0.04)
        end
        if not aliveGen(gen) then return "stale", "generation" end
        if fell then
            lastWhy = "персонаж провалился/сместился после удержания"
            logLine("teleport fall detected destY=" .. fmt(dest.Y) .. " label=" .. label .. " attempt=" .. attempt)
            if attempt < T.MaxSettleRetry then
                raiseY += 10.0
                setStatus("Телепорт: небольшой провал — пробую выше", lastWhy)
                task.wait(0.15)
            end
        else
            if not stable then lastWhy = "персонаж не встал на опору после переноса" end
            if stable then
                if T.StreamWait and T.StreamWait > 0 then
                    local untilT = now() + T.StreamWait
                    while aliveGen(gen) and now() < untilT do task.wait(0.04) end
                    if not aliveGen(gen) then return "stale", "generation" end
                    local ww, settleWhy = readWorld()
                    if not ww or ww.character ~= character or serial ~= S.charSerial then return "respawn", settleWhy or "персонаж сменился" end
                end
                local ww = readWorld()
                if not ww or ww.character ~= character or serial ~= S.charSerial then return "respawn", "персонаж сменился" end
                local movedAway = vecDist(ww.position, dest)
                if movedAway > (tonumber(T.RollbackDistance) or 120.0) then
                    lastWhy = string.format("откат/смещение на %.0f studs от точки переноса", movedAway)
                    logLine("teleport rollback detected moved=" .. fmt(movedAway) .. " label=" .. label .. " attempt=" .. attempt)
                    if attempt < T.MaxSettleRetry then
                        setStatus("Перенос откатило — пробую мельче/выше", lastWhy)
                        task.wait(0.15)
                    end
                else
                    -- v4.6: «долетел» ещё не значит «предмет доступен». Проверяем
                    -- фактическую дистанцию от места посадки до живого prompt.
                    local landingOk, landingProblem = true, nil
                    if CONFIG.Routing.Enabled and not rec.isPatrol then
                        local cfgOk, maxD = promptConfigCheck(rec)
                        local curPos = safeGet(rec.part, "Position")
                        if vector(curPos) then rec.pos = curPos end
                        if cfgOk and finite(maxD) and vector(rec.pos) then
                            local dItem = vecDist(ww.position, rec.pos)
                            local dyItem = math.abs(ww.position.Y - rec.pos.Y)
                            local safeReach = maxD - CONFIG.RangeMargin
                            if dItem > safeReach or dyItem > CONFIG.MaxVerticalDiff then
                                landingOk = false
                                landingProblem = string.format("посадка далеко от предмета: %.1f studs (лимит %.1f), перепад Y %.1f (лимит %.1f)",
                                    dItem, safeReach, dyItem, CONFIG.MaxVerticalDiff)
                            end
                        end
                    end
                    if not landingOk then
                        C.teleportMisses = (C.teleportMisses or 0) + 1
                        Routing.markBad(rec, landingProblem, "arrival-miss", now())
                        logLine(string.format("ROUTING arrival miss item=%s landed=%s target=%s moved=%.1f %s",
                            label, tostring(ww.position), tostring(rec.pos), movedAway, tostring(landingProblem)))
                        setStatus("Маршрут: посадка мимо «" .. label .. "», площадка в карантине", landingProblem)
                        return "unreachable", landingProblem
                    end
                    rec.distance = vecDist(ww.position, rec.pos)
                    logLine("teleported OK [" .. tostring(flyMode) .. "] -> " .. label .. " pos=" .. tostring(ww.position) .. " state=" .. tostring(ww.stateName))
                    return "arrived", ""
                end
            end
        end
    end
    return "unreachable", lastWhy
end

-- ============================================================================
-- 10. ДВИЖЕНИЕ: один маршрут, один привод Humanoid:Move, никаких записей физики
-- ============================================================================
local MoveBudget = { times = {}, lastAt = -math.huge }
-- Это НЕ таблица целей и не обещание, что предмет сейчас там лежит. Это лишь
-- опорные точки для пешего обхода уже известных нам областей выпадения YBA,
-- чтобы сервер/стриминг загрузил рядом объекты. Список восстановлен из прежнего
-- локального файла YBA_WalkRouter_spawns.json (наблюдения на этом же MuMu).
-- Устаревшие/недостижимые точки безопасно пропускаются; предмет выбирается
-- только по живому Instance из Workspace.
local PATROL_ANCHORS = {
    { label = "район 1", pos = Vector3.new(-63.118, -0.717, -546.633) },
    { label = "район 2", pos = Vector3.new(-210.039, -0.938, -615.355) },
    { label = "район 3", pos = Vector3.new(-307.252, 0.178, -613.479) },
    { label = "район 4", pos = Vector3.new(-311.716, 3.315, -470.842) },
    { label = "район 5", pos = Vector3.new(-398.270, 3.990, -491.081) },
    { label = "район 6", pos = Vector3.new(-452.347, 2.445, -619.534) },
    { label = "район 7", pos = Vector3.new(-357.207, -2.719, -383.107) },
    { label = "район 8", pos = Vector3.new(-179.784, 0.576, -398.880) },
    { label = "район 9", pos = Vector3.new(-398.757, -0.453, -295.149) },
    { label = "район 10", pos = Vector3.new(-391.472, 3.143, -239.120) },
    { label = "район 11", pos = Vector3.new(147.453, 0.617, -593.979) },
    { label = "район 12", pos = Vector3.new(116.645, -31.221, -385.547) },
    { label = "район 13", pos = Vector3.new(159.038, -0.715, -392.900) },
    { label = "район 14", pos = Vector3.new(133.972, 0.680, -334.251) },
    { label = "район 15", pos = Vector3.new(-21.447, -0.657, -338.828) },
    { label = "район 16", pos = Vector3.new(79.157, -32.269, -292.045) },
    { label = "район 17", pos = Vector3.new(121.438, -0.555, -270.427) },
    { label = "район 18", pos = Vector3.new(211.898, -32.386, -267.296) },
    { label = "район 19", pos = Vector3.new(173.033, -31.089, -199.562) },
    { label = "район 20", pos = Vector3.new(69.007, -0.185, -168.109) },
    { label = "район 21", pos = Vector3.new(217.921, -0.802, -175.577) },
    { label = "район 22", pos = Vector3.new(294.075, -1.061, -213.179) },
    { label = "район 23", pos = Vector3.new(340.003, -32.112, -119.757) },
    { label = "район 24", pos = Vector3.new(371.886, -30.882, -189.694) },
    { label = "район 25", pos = Vector3.new(31.209, -1.583, -894.648) },
    { label = "район 26", pos = Vector3.new(384.670, -31.971, -266.683) },
    { label = "район 27", pos = Vector3.new(435.982, 7.224, -231.783) },
    { label = "район 28", pos = Vector3.new(174.648, -2.630, -142.621) },
    { label = "район 29", pos = Vector3.new(-145.761, -0.653, -287.109) },
    { label = "район 30", pos = Vector3.new(-71.566, -0.076, -179.993) },
    { label = "район 31", pos = Vector3.new(-67.819, -0.453, -118.073) },
    { label = "район 32", pos = Vector3.new(-96.549, -33.686, -32.964) },
    { label = "район 33", pos = Vector3.new(82.550, -31.599, -63.559) },
    { label = "район 34", pos = Vector3.new(136.338, -30.967, -34.169) },
    { label = "район 35", pos = Vector3.new(175.438, 2.597, -41.784) },
    { label = "район 36", pos = Vector3.new(171.638, 4.496, 29.608) },
    { label = "район 37", pos = Vector3.new(123.571, 4.822, 82.058) },
    { label = "район 38", pos = Vector3.new(227.680, -33.444, 27.316) },
    { label = "район 39", pos = Vector3.new(170.887, -0.775, 175.067) },
}
local function pruneMoves(t)
    local kept = {}
    for _, ts in ipairs(MoveBudget.times) do
        if t - ts < CONFIG.MoveWindow then kept[#kept + 1] = ts end
    end
    MoveBudget.times = kept
end
local function canMove(t)
    pruneMoves(t)
    if t - MoveBudget.lastAt < CONFIG.MoveInterval then return false end
    if #MoveBudget.times >= CONFIG.MoveLimit then return false end
    return true
end
local function recordMove(t)
    MoveBudget.lastAt = t
    MoveBudget.times[#MoveBudget.times + 1] = t
end

local function destroyRoute()
    stopDrive()
    if S.route and S.route.path then pcall(function() S.route.path:Destroy() end) end
    S.route = nil
end

local function standPoint(world, rec)
    -- Цель Pathfinding — точка на полу рядом с предметом со стороны персонажа, а не
    -- центр маленькой картинки/модели и не фиксированная точка спавна.
    local target = rec.pos
    local horiz = Vector3.new(target.X - world.position.X, 0, target.Z - world.position.Z)
    local maxD = safeGet(rec.instance, "MaxActivationDistance")
    if not finite(maxD) then maxD = 4 end
    local hd = horiz.Magnitude
    if hd < 0.05 then return target end
    -- Учитываем вертикальный перепад и радиус финального waypoint: даже остановка
    -- чуть не доходя до расчётной точки должна оставлять запас до MaxActivationDistance.
    local allowed3D = maxD - CONFIG.RangeMargin - 0.15
    local vertical = math.abs(world.position.Y - target.Y)
    local horizontalBudget = allowed3D > vertical and math.sqrt(allowed3D * allowed3D - vertical * vertical) or 0.2
    local away = clamp(maxD * 0.28, 0.70, 2.50)
    away = math.min(away, math.max(0.20, horizontalBudget - 0.35))
    away = math.min(away, math.max(0.30, hd - 0.20))
    local dir = horiz.Unit
    local desired = target - dir * away
    -- Опускаем точку маршрута на пол лучом вниз; сам предмет/часть исключаем.
    local ok, hit = pcall(function()
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { world.character, rec.root or rec.part }
        return Workspace:Raycast(target + Vector3.new(0, 3.0, 0), Vector3.new(0, -18.0, 0), params)
    end)
    if ok and hit and vector(hit.Position) then
        return Vector3.new(desired.X, hit.Position.Y, desired.Z)
    end
    return desired
end

local function computeRoute(world, rec, gen)
    if not aliveGen(gen) then return nil, "generation" end
    local goal = rec.isPatrol and rec.pos or standPoint(world, rec)
    if not vector(goal) or not vector(world.position) then return nil, "невалидная точка маршрута" end
    if vecDist(world.position, goal) > 10000 then return nil, "слишком далёкая точка" end
    local okCreate, path = pcall(function()
        return PathfindingService:CreatePath({
            AgentRadius = CONFIG.AgentRadius,
            AgentHeight = CONFIG.AgentHeight,
            AgentCanJump = CONFIG.AgentCanJump,
            AgentMaxSlope = CONFIG.AgentMaxSlope,
            WaypointSpacing = CONFIG.WaypointSpacing,
        })
    end)
    if not okCreate or path == nil then return nil, "CreatePath недоступен" end
    local started = now()
    local okCompute, computeErr = pcall(function() path:ComputeAsync(world.root.Position, goal) end)
    if not aliveGen(gen) then
        pcall(function() path:Destroy() end)
        return nil, "generation"
    end
    if not okCompute then
        pcall(function() path:Destroy() end)
        return nil, "ComputeAsync: " .. tostring(computeErr)
    end
    if now() - started > CONFIG.PathMaxAge then
        pcall(function() path:Destroy() end)
        return nil, "маршрут считался слишком долго"
    end
    if path.Status ~= Enum.PathStatus.Success then
        local st = tostring(path.Status)
        pcall(function() path:Destroy() end)
        return nil, "Pathfinding: " .. st
    end
    local okW, wps = pcall(function() return path:GetWaypoints() end)
    if not okW or type(wps) ~= "table" or #wps == 0 then
        pcall(function() path:Destroy() end)
        return nil, "пустой список waypoint"
    end
    local clean = {}
    for _, wp in ipairs(wps) do
        if #clean >= CONFIG.MaxWaypoints then break end
        local p = safeGet(wp, "Position")
        if vector(p) then
            clean[#clean + 1] = { pos = p, action = safeGet(wp, "Action") }
        end
    end
    if #clean == 0 then pcall(function() path:Destroy() end); return nil, "waypoint невалидны" end
    return {
        path = path, waypoints = clean, index = 1, goal = goal, created = now(),
        lastMoveAt = -math.huge, lastProgressAt = now(), progressPos = world.position,
        replans = 0, stuck = 0, startAt = started, blockedTicks = 0,
    }, nil
end

local function forwardClear(world, dir)
    -- Только проверка наличия пола впереди (не «луч-стена»): направление и повороты
    -- задаёт Pathfinding waypoint, а обычные препятствия обходятся маршрутом/прыжком.
    local look = math.min(3.2, world.speed * 0.12 + 1.05)
    local probes = 3
    for i = 1, probes do
        local at = dir * (look * i / probes)
        local ok, hit = pcall(function()
            local params = RaycastParams.new()
            params.FilterType = Enum.RaycastFilterType.Exclude
            params.FilterDescendantsInstances = { world.character }
            return Workspace:Raycast(world.position + at + Vector3.new(0, 0.75, 0), Vector3.new(0, -5.6, 0), params)
        end)
        if not ok then return false, "проверка пола недоступна" end
        if hit == nil then return false, "впереди нет видимого пола" end
    end
    return true, ""
end

local function standardJump(world, route, why)
    if not CONFIG.AllowStandardJump then return false, "jump disabled" end
    local t = now()
    if route.jumpUntil and t < route.jumpUntil + 0.18 then return false, "already jumping" end
    if (route.jumpCount or 0) >= CONFIG.MaxJumpTries then return false, "jump tries exhausted" end
    local ok = pcall(function()
        world.humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
    end)
    if not ok then return false, "ChangeState unavailable" end
    route.jumpCount = (route.jumpCount or 0) + 1
    route.jumpUntil = t + 0.80
    logLine(string.format("standard jump #%d (%s) waypoint=%s pos=%s", route.jumpCount,
        tostring(why), tostring(route.index), tostring(world.root.Position)))
    return true, ""
end

local function abandonTarget(reason, cooldown)
    if S.target then
        S.skipUntil = S.skipUntil or {}
        S.skipUntil[S.target.instance] = now() + (cooldown or CONFIG.UnreachableCooldown)
    end
    S.target = nil
    S.manualFor = nil
    destroyRoute()
    setStatus(reason or "Цель пропала; ищу снова", S.detailStatus)
end

local function navigateTo(gen, rec, world, charSerial)
    local started = now()
    local route = S.route
    local lastReplanAt = -math.huge
    local replanCount = 0
    local waitReason = ""
    while aliveGen(gen) do
        local w, whyWorld = readWorld()
        if not w then
            stopDrive(); destroyRoute()
            return "respawn", whyWorld or "персонаж пропал"
        end
        if w.character ~= world.character or charSerial ~= S.charSerial then
            stopDrive(); destroyRoute()
            return "respawn", "персонаж сменился"
        end
        world = w
        if not rec.isPatrol then
            local okInst, whyInst = validPromptInstance(rec)
            if not okInst then
                stopDrive(); destroyRoute()
                return "lost", whyInst
            end
            local cfgOk, cfgWhy = promptConfigCheck(rec)
            if not cfgOk then
                stopDrive(); destroyRoute()
                return "lost", cfgWhy
            end
        end
        local t = now()
        local routeLimit = rec.isPatrol and CONFIG.Patrol.MaxRouteSeconds or CONFIG.MaxRouteSeconds
        if t - started > routeLimit then
            stopDrive(); destroyRoute()
            return "timeout", "маршрут длиннее лимита времени"
        end
        -- Если уже реально можем штатно взаимодействовать — остановка и проверка на месте.
        if not rec.isPatrol and pickupReady(rec, world, true) then
            stopDrive(); destroyRoute()
            return "arrived", ""
        end
        if rec.isPatrol then
            -- Асинхронный подхват: если во время пешего патруля появился реальный
            -- подходящий предмет — прекращаем идти к опорной точке и выбираем его.
            for _, found in pairs(S.seen) do
                if found.eligible and found.present and found.instance and S.attempts[found.instance] == nil
                    and (not S.skipUntil or not S.skipUntil[found.instance] or t >= S.skipUntil[found.instance]) then
                    stopDrive(); destroyRoute()
                    return "preempt", "найден живой предмет во время патруля"
                end
            end
        end
        rec.distance = vecDist(world.position, rec.pos)
        if not route then
            if t - lastReplanAt < 0.8 then
                if t - started > 2.0 and waitReason ~= "" then
                    destroyRoute()
                    return "unreachable", waitReason
                end
                task.wait(CONFIG.StepSleep)
                if not aliveGen(gen) then break end
                continue
            end
            if replanCount > CONFIG.MaxReplans then
                destroyRoute()
                return "unreachable", waitReason ~= "" and waitReason or "слишком много перестроений"
            end
            local built, buildWhy = computeRoute(world, rec, gen)
            if not aliveGen(gen) then destroyRoute(); return "stale", "generation" end
            if not built then
                lastReplanAt = now()
                replanCount += 1
                waitReason = buildWhy or "нет пути"
                setStatus(rec.isPatrol and "Патруль: ищу проход" or "Ищу обходной маршрут", tostring(buildWhy))
                -- Даём короткую паузу, но не крутим Pathfinding каждый кадр.
                local retryAt = lastReplanAt + 0.8
                while aliveGen(gen) and now() < retryAt do
                    task.wait(CONFIG.StepSleep)
                    local ww = readWorld()
                    if not ww or charSerial ~= S.charSerial then stopDrive(); return "respawn", "персонаж сменился" end
                end
                if not aliveGen(gen) then break end
                continue
            end
            route = built
            S.route = built
            S.currentRouteStatus = string.format("маршрут: %d waypoint, перестроений %d", #built.waypoints, replanCount)
            logLine((rec.isPatrol and "route built patrol=" or "route built target=") .. rec.name
                .. " waypoints=" .. #built.waypoints .. " replans=" .. replanCount)
        end
        local wps = route.waypoints
        local wp = wps[route.index]
        if not wp then
            stopDrive(); destroyRoute()
            return "arrived", ""
        end
        local pos = world.root.Position
        local final = route.index == #wps
        local reachRadius = final and (rec.isPatrol and CONFIG.Patrol.ArriveRadius or CONFIG.ArrivalRadius)
            or math.min(CONFIG.WaypointRadius, 1.10)
        local dWp = flatDist(pos, wp.pos)
        if dWp <= reachRadius then
            route.index += 1
            route.blockedTicks = 0
            if route.index > #wps then
                stopDrive(); destroyRoute()
                return "arrived", ""
            end
            task.wait(CONFIG.StepSleep)
            continue
        end
        local dir = Vector3.new(wp.pos.X - pos.X, 0, wp.pos.Z - pos.Z)
        if dir.Magnitude < 0.01 then
            route.index += 1
            task.wait(CONFIG.StepSleep)
            continue
        end
        dir = dir.Unit
        if not vector(dir) or not finite(dir.X) or not finite(dir.Z) then
            stopDrive(); destroyRoute()
            return "unreachable", "невалидное направление"
        end
        -- Штатный прыжок для Jump-waypoint Pathfinding (ступени/бордюры/узкий разрыв).
        local wpIsJump = wp.action ~= nil and (
            (typeof(wp.action) == "EnumItem" and wp.action.Name == "Jump")
            or wp.action == Enum.PathWaypointAction.Jump)
        if wpIsJump and route.lastJumpActionIndex ~= route.index then
            route.lastJumpActionIndex = route.index
            local okJ = standardJump(world, route, "Pathfinding Jump waypoint")
            if okJ then setStatus("Штатный прыжок по маршруту", "Humanoid:ChangeState(Jumping)") end
        end
        -- Проверка фактического смещения. Таймеры здесь — только окно наблюдения, без действий.
        local moved = vecDist(pos, route.progressPos)
        if moved >= 0.22 then
            route.progressPos = pos
            route.lastProgressAt = t
        elseif t - route.lastProgressAt >= CONFIG.StuckWindow then
            route.stuck += 1
            route.blockedTicks += 1
            stopDrive()
            if route.stuck < 3 and standardJump(world, route, "затор/ступень") then
                route.progressPos = pos
                route.lastProgressAt = t
                route.blockedTicks = 0
                setStatus("Упираюсь — пробую штатный прыжок", S.detailStatus)
                task.wait(0.12)
                continue
            end
            if route.stuck >= 3 or replanCount >= CONFIG.MaxReplans then
                destroyRoute()
                C.routeReplans = (C.routeReplans or 0) + 1
                return "timeout", "персонаж не сдвигается (stuck)"
            end
            stopDrive()
            destroyRoute()
            lastReplanAt = t
            replanCount += 1
            waitReason = "застревание: нужен обход"
            setStatus("Застрял — перестраиваю путь", waitReason)
            task.wait(0.32)
            continue
        end
        -- Проверяем только пропажу пола. Во время штатного прыжка горизонтальное
        -- управление к waypoint продолжается, поэтому разрыв можно перелететь.
        local clear, whyClear = true, ""
        if not (route.jumpUntil and t <= route.jumpUntil) then
            clear, whyClear = forwardClear(world, dir)
        end
        if not clear then
            stopDrive()
            if standardJump(world, route, whyClear) then
                route.progressPos = pos
                route.lastProgressAt = t
                route.blockedTicks = 0
                setStatus("Штатный прыжок: " .. tostring(whyClear), "без изменения физических свойств")
                task.wait(0.12)
                continue
            end
            route.blockedTicks += 1
            if route.blockedTicks >= 2 then
                stopDrive(); destroyRoute()
                if replanCount >= CONFIG.MaxReplans then
                    return "timeout", whyClear
                end
                lastReplanAt = t
                replanCount += 1
                waitReason = whyClear
                setStatus("Препятствие/нет пола — перестраиваю", whyClear)
                setStatus(whyClear, "безопасная пауза")
                local untilT = t + 0.45
                while aliveGen(gen) and now() < untilT do
                    task.wait(CONFIG.StepSleep)
                    local ww = readWorld()
                    if not ww or charSerial ~= S.charSerial then stopDrive(); return "respawn", "персонаж сменился" end
                end
            else
                setStatus("Осматриваю путь", whyClear)
                task.wait(CONFIG.StepSleep)
            end
            if not aliveGen(gen) then break end
            continue
        end
        route.blockedTicks = 0
        if canMove(t) then
            local moveErr
            local okM
            if CONFIG.Patrol.UseMoveTo then
                -- MoveTo задаёт штатную цель движения Humanoid; стандартные контролы
                -- игрока не перетирают её нулевым Move каждый кадр. Проверено живьём:
                -- Humanoid:Move в YBA оказался недостаточен, MoveTo реально сдвигает персонажа.
                okM, moveErr = pcall(function() world.humanoid:MoveTo(wp.pos) end)
            else
                okM, moveErr = pcall(function() world.humanoid:Move(dir, false) end)
            end
            if not okM then
                stopDrive()
                return "unreachable", "Humanoid Move/MoveTo ошибка: " .. tostring(moveErr)
            end
            recordMove(t)
            route.lastMoveAt = t
            C.debugMoveCalls = (C.debugMoveCalls or 0) + 1
            if CONFIG.Patrol.Debug and (C.debugMoveCalls <= 8 or C.debugMoveCalls % 20 == 0) then
                local kind = rec.isPatrol and "patrol" or "target"
                logLine(string.format("%s move #%d dir=(%.2f,%.2f,%.2f) wp=%s pos=%s state=%s walk=%s",
                    kind, C.debugMoveCalls, dir.X, dir.Y, dir.Z, tostring(wp.pos), tostring(world.root.Position),
                    tostring(world.stateName), tostring(world.rawWalkSpeed)))
                print(string.format("[YBA-MOVE] %s #%d pos=%s wp=%s state=%s walk=%s",
                    kind, C.debugMoveCalls, tostring(world.root.Position), tostring(wp.pos),
                    tostring(world.stateName), tostring(world.rawWalkSpeed)))
            end
        end
        if rec.isPatrol then
            setStatus(string.format("Патруль %d/%d • до точки %.1f studs", rec.index or 0,
                #PATROL_ANCHORS, rec.distance or vecDist(world.position, rec.pos)), S.detailStatus)
        else
            setStatus(string.format("Иду к «%s» • %.1f studs", rec.name, rec.distance or vecDist(world.position, rec.pos)))
        end
        task.wait(CONFIG.StepSleep)
    end
    destroyRoute()
    return "stale", "generation"
end

-- ============================================================================
-- 11. ПОДБОР: одна заявка, окно наблюдения, ручной повтор с backoff
-- ============================================================================
local rngState = 8675309
local function rng01()
    rngState = (rngState * 16807) % 2147483647
    if rngState <= 0 then rngState = 1 end
    return rngState / 2147483647
end

local function abandonInFlight(reason)
    local a = S.inFlight
    if not a then return end
    S.inFlight = nil
    if a.state == "calling" or a.state == "verifying" then
        a.state = "unknown-" .. tostring(reason)
        a.finishedAt = now()
        C.unknown += 1
        Rate.onFailure("unknown")
        local rec = a.rec
        if rec then rec.attemptState = a.state end
        local idx = math.min(a.count, #CONFIG.ManualBackoff)
        a.retryAt = a.count < CONFIG.MaxManualAttempts and (now() + CONFIG.ManualBackoff[idx]) or nil
        logLine("in-flight -> unknown (" .. tostring(reason) .. ") item=" .. tostring(rec and rec.name))
    end
end

local function afterAttempt(rec, attempt, state, kind)
    attempt.state = state
    attempt.finishedAt = now()
    rec.attemptState = state
    if attempt.count < CONFIG.MaxManualAttempts then
        local idx = math.min(attempt.count, #CONFIG.ManualBackoff)
        attempt.retryAt = now() + CONFIG.ManualBackoff[idx]
    else
        attempt.retryAt = nil
    end
    if S.attempts[rec.instance] == attempt then S.attempts[rec.instance] = attempt end
    S.nextPickupAt = now() + CONFIG.PostResultCooldown
    S.target = nil
    S.manualFor = nil
    S.lastAttemptRec = rec
    logLine(string.format("outcome=%s sent=%d confirmed=%d ignored=%d unknown=%d", state, C.sent, C.confirmed, C.ignored, C.unknown))
    return kind or state
end

local function promptStillBound(rec)
    local ok, val = pcall(function()
        local p, host, root = rec.instance, rec.host, rec.root
        return p ~= nil and host ~= nil and root ~= nil and p.Parent == host and p:IsDescendantOf(host)
            and host:IsDescendantOf(Workspace) and root:IsDescendantOf(Workspace)
    end)
    return ok and val == true
end

local function attemptAndVerify(gen, rec, world, serial)
    local readyNow, info = pickupReady(rec, world, true)
    if not readyNow then
        abandonTarget("Перед подбором проверка не пройдена: " .. tostring(info), CONFIG.UnreachableCooldown)
        return "precheck"
    end
    local t0 = now()
    local allowedAt = Rate.nextAllowed(t0)
    local hold = finite(info.hold) and info.hold or 0
    local plannedAt = allowedAt + CONFIG.PreDelay + hold + rng01() * CONFIG.Jitter
    S.plan = { at = plannedAt, target = rec }
    while aliveGen(gen) and now() < plannedAt do
        local w, why = readWorld()
        if not w then
            S.plan = nil
            return serial ~= S.charSerial and "respawn" or "world"
        end
        if serial ~= S.charSerial then S.plan = nil; return "respawn" end
        local okNow, check = pickupReady(rec, w, true)
        if not okNow then
            S.plan = nil
            -- например, игрок открыл меню/предмет исчез до намерения — заявки не было.
            abandonTarget("Цель перестала подходить до заявки: " .. tostring(check), CONFIG.UnreachableCooldown)
            return "precheck"
        end
        world = w
        setStatus(string.format("Готовлю подбор «%s» • %.1f с", tostring(rec.name), math.max(0, plannedAt - now())))
        task.wait(0.045)
    end
    if not aliveGen(gen) then S.plan = nil; return "stale" end
    S.plan = nil
    -- Последняя проверка непосредственно перед вызовом; yield между ней и вызовом недопустим.
    local w, why = readWorld()
    if not w or serial ~= S.charSerial or w.character ~= world.character then return "respawn" end
    if S.inFlight then return "busy" end
    local ready, lastInfo = pickupReady(rec, w, true)
    if not ready then
        abandonTarget("Проверка перед вызовом не пройдена: " .. tostring(lastInfo), CONFIG.UnreachableCooldown)
        return "precheck"
    end
    local checkRate = Rate.nextAllowed(now())
    if now() < checkRate then
        -- Джиттер/окно не сокращаются. Ждём новое разрешённое время следующим циклом.
        S.nextPickupAt = math.max(S.nextPickupAt or 0, checkRate)
        setStatus("Пауза окна частоты", "ожидание " .. fmt(checkRate - now()) .. " с")
        return "wait"
    end
    local callT = now()
    local inventoryBeforeNamed, inventoryBeforeTotal
    local inventoryArmed = CONFIG.InventoryFeedback == true and type(sellCountTools) == "function"
    if inventoryArmed then
        inventoryBeforeNamed = sellCountTools(rec.name)
        inventoryBeforeTotal = sellCountTools(nil)
    end
    local attempt = {
        rec = rec, instance = rec.instance, name = rec.name, count = (rec.attempts or 0) + 1,
        started = callT, state = "calling", triggered = false,
        inventoryBefore = inventoryBeforeNamed, inventoryTotalBefore = inventoryBeforeTotal,
    }
    rec.attempts = attempt.count
    S.attempts[rec.instance] = attempt
    S.inFlight = attempt
    local okCall, callErr = pcall(API.fire, rec.instance)
    -- Настоящая отправка фиксируется только после успешного возврата executor-функции.
    if not okCall then
        C.attempts += 1
        C.errors += 1
        C.lastSentAt = math.max(C.lastSentAt or 0, now())
        Rate.onFailure("unknown")
        C.unknown += 1
        logLine("fire error: " .. tostring(callErr) .. " item=" .. tostring(rec.name))
        S.inFlight = nil
        return afterAttempt(rec, attempt, "call-error", "error")
    end
    attempt.sentAt = now()
    attempt.state = "verifying"
    C.sent += 1
    C.attempts += 1
    Rate.record(attempt.sentAt)
    logLine(string.format("SENT item=%s instance=%s distance=%.2f reach=%.2f hold=%.2f",
        tostring(rec.name), tostring(rec.instance), lastInfo.distance, lastInfo.maxD, lastInfo.hold))
    setStatus(string.format("Заявка отправлена: «%s»; жду результат", tostring(rec.name)))
    local deadline = attempt.sentAt + CONFIG.VerifySeconds
    while aliveGen(gen) do
        if S.inFlight ~= attempt then
            -- STOP/PAUSE/смерть уже закрыли заявку как unknown. Никаких поздних действий.
            return "aborted"
        end
        -- Ответ не приписываем прежнему персонажу: при смене/потере корня заявка
        -- становится unknown, даже если CharacterRemoving почему-то не пришёл.
        local stillWorld, stillWhy = readWorld()
        if not stillWorld or serial ~= S.charSerial or stillWorld.character ~= world.character then
            attempt.state = "unknown-character-lost"
            attempt.finishedAt = now()
            S.inFlight = nil
            C.unknown += 1
            Rate.onFailure("unknown")
            local idx = math.min(attempt.count, #CONFIG.ManualBackoff)
            attempt.retryAt = attempt.count < CONFIG.MaxManualAttempts and (now() + CONFIG.ManualBackoff[idx]) or nil
            rec.attemptState = attempt.state
            S.lastAttemptRec = rec
            logLine("UNKNOWN: character/world lost during verification item=" .. tostring(rec.name) .. " why=" .. tostring(stillWhy))
            setStatus("Персонаж/мир сменился во время проверки — результат неизвестен")
            return "respawn"
        end
        local t = now()
        local feedback = nil
        if type(CONFIG.Feedback) == "function" then
            local okFb, fb = pcall(CONFIG.Feedback, rec.instance, rec)
            if okFb then feedback = fb end
        end
        if feedback == "confirmed" or feedback == "collected" then
            attempt.triggered = true
            S.inFlight = nil
            C.confirmed += 1
            Rate.onConfirm()
            logLine("CONFIRMED by Feedback item=" .. tostring(rec.name))
            setStatus(string.format("Подтверждено получение: «%s»", tostring(rec.name)))
            return afterAttempt(rec, attempt, "confirmed", "confirmed")
        elseif feedback == "ignored" or feedback == "rejected" then
            S.inFlight = nil
            C.ignored += 1
            C.skipped += 1
            Rate.onFailure("ignored")
            logLine("IGNORED by Feedback item=" .. tostring(rec.name))
            setStatus(string.format("Без эффекта: «%s»; темп снижен", tostring(rec.name)))
            return afterAttempt(rec, attempt, "ignored", "ignored")
        end
        -- Встроенная проверенная обратная связь: выросло ли реальное число Tool
        -- в Backpack/Character после вызова. Не рост prompt и не деньги продажи.
        if inventoryArmed then
            local inventoryAfterNamed = sellCountTools(rec.name)
            local inventoryAfterTotal = sellCountTools(nil)
            if inventoryAfterNamed > inventoryBeforeNamed or inventoryAfterTotal > inventoryBeforeTotal then
                attempt.triggered = true
                attempt.inventoryAfter = inventoryAfterNamed
                S.inFlight = nil
                C.confirmed += 1
                C.inventoryConfirmed = (C.inventoryConfirmed or 0) + 1
                Rate.onConfirm()
                logLine(string.format("CONFIRMED by inventory item=%s named %d->%d total %d->%d level=%d",
                    tostring(rec.name), inventoryBeforeNamed, inventoryAfterNamed,
                    inventoryBeforeTotal, inventoryAfterTotal, C.level))
                setStatus(string.format("Подтверждено инвентарём: «%s»", tostring(rec.name)),
                    string.format("Tool +%d; темп восстановлен до уровня %d", math.max(inventoryAfterNamed - inventoryBeforeNamed, inventoryAfterTotal - inventoryBeforeTotal), C.level))
                return afterAttempt(rec, attempt, "confirmed-inventory", "confirmed")
            end
        end
        if not promptStillBound(rec) then
            if not attempt.vanishAt then attempt.vanishAt = t end
            -- Исчезновение может быть и подбором, и выгрузкой. Это НЕ подтверждение.
            if t - attempt.vanishAt >= CONFIG.VanishSettle or t >= deadline then
                S.inFlight = nil
                C.unknown += 1
                C.visibilityLost += 1
                Rate.onFailure("unknown")
                logLine("UNKNOWN: instance disappeared after request; not counted as collected, item=" .. tostring(rec.name))
                setStatus(string.format("«%s» исчез — результат неизвестен", tostring(rec.name)), "не засчитано как собранное")
                return afterAttempt(rec, attempt, "unknown-vanished", "unknown")
            end
        elseif t >= deadline then
            S.inFlight = nil
            local enabled = safeGet(rec.instance, "Enabled")
            local visible = safeGet(rec.instance, "Visible")
            if attempt.triggered or enabled ~= true or visible == false then
                C.unknown += 1
                Rate.onFailure("unknown")
                local whyUnk = attempt.triggered and "trigger signal без подтверждения сервера"
                    or (enabled ~= true and "prompt стал неактивен" or "prompt скрыт")
                logLine("UNKNOWN: " .. whyUnk .. " item=" .. tostring(rec.name))
                setStatus(string.format("«%s»: ответ не подтверждён", tostring(rec.name)), whyUnk)
                return afterAttempt(rec, attempt, "unknown-unconfirmed", "unknown")
            else
                C.ignored += 1
                C.skipped += 1
                Rate.onFailure("ignored")
                logLine("IGNORED: prompt still enabled after window item=" .. tostring(rec.name))
                setStatus(string.format("Ничего не изменилось: «%s»; без автоповтора", tostring(rec.name)))
                return afterAttempt(rec, attempt, "ignored", "ignored")
            end
        end
        task.wait(0.045)
    end
    return "stale"
end

-- ============================================================================
-- 11b. ПРОДАЖА ПЕРЕПОЛНЕННЫХ РЕСУРСОВ. Живой протокол ShiftPlox проверен вручную:
-- инвентарь = Tool в Backpack/Character; активный prompt торговца открывает
-- DialogueGui; «I'd like to sell this...» → «Deal.» → количество → деньги растут,
-- Tool исчезает. Клики отправляются через штатный Roblox VirtualInputManager.
-- ============================================================================
local Seller = {}

local function sellChildren(obj)
    local ok, list = pcall(function() return obj:GetChildren() end)
    if ok and list then return list end
    return {}
end

sellCountTools = function(name)
    local pl = Players.LocalPlayer
    local n = 0
    for _, container in ipairs({ pl and pl:FindFirstChild("Backpack"), pl and pl.Character }) do
        if container then
            for _, obj in ipairs(sellChildren(container)) do
                if isA(obj, "Tool") and (name == nil or string.lower(tostring(safeGet(obj, "Name") or "")) == string.lower(tostring(name))) then n += 1 end
            end
        end
    end
    return n
end

sellReadMoney = function()
    local pl = Players.LocalPlayer
    local gui = pl and pl:FindFirstChild("PlayerGui")
    local cur = gui and gui:FindFirstChild("CurrencyGui")
    local cc = cur and cur:FindFirstChild("CurrencyContainer")
    local mn = cc and cc:FindFirstChild("Money")
    local contents = mn and mn:FindFirstChild("Contents")
    local txt = contents and contents:FindFirstChild("Text")
    local raw = safeGet(txt, "Text")
    if raw == nil then return nil end
    local digits = string.gsub(tostring(raw), "[^%d]", "")
    if digits == "" then return nil end
    return tonumber(digits)
end

local function sellDialogueScreen()
    local pl = Players.LocalPlayer
    local gui = pl and pl:FindFirstChild("PlayerGui")
    local d = gui and gui:FindFirstChild("DialogueGui")
    if not d then return nil end
    if safeGet(d, "Enabled") == false then return nil end
    return d
end

local function sellButtonVisible(d)
    local pl = Players.LocalPlayer
    local gui = pl and pl:FindFirstChild("PlayerGui")
    local cur = d
    while cur and cur ~= gui do
        local ok, isGui = pcall(function() return cur:IsA("GuiObject") end)
        if ok and isGui and safeGet(cur, "Visible") == false then return false end
        cur = parentOf(cur)
    end
    return cur == gui
end

local function sellButtons()
    local res = {}
    local screen = sellDialogueScreen()
    if not screen then return res end
    local ok, list = pcall(function() return screen:GetDescendants() end)
    if not ok or not list then return res end
    for _, d in ipairs(list) do
        if isA(d, "TextButton") and sellButtonVisible(d) then
            local txt = safeGet(d, "Text")
            local ap, as = safeGet(d, "AbsolutePosition"), safeGet(d, "AbsoluteSize")
            local okv, ax, ay = pcall(function() return ap.X, ap.Y end)
            local oks, sx, sy = pcall(function() return as.X, as.Y end)
            if type(txt) == "string" and #txt > 0 and okv and oks and finite(ax) and finite(ay) and finite(sx) and finite(sy) then
                res[#res + 1] = { obj = d, text = txt, x = ax + sx / 2, y = ay + sy / 2 }
            end
        end
    end
    table.sort(res, function(a, b)
        if math.abs(a.y - b.y) > 4 then return a.y < b.y end
        return a.x < b.x
    end)
    return res
end

local function sellFindButton(list, words)
    for _, b in ipairs(list) do
        local low = string.lower(b.text)
        for _, w in ipairs(words) do
            if string.find(low, string.lower(w), 1, true) then return b end
        end
    end
    return nil
end

local function sellButtonSig(list)
    local a = {}
    for i, b in ipairs(list) do a[i] = b.text end
    return table.concat(a, "|")
end

local function sellWaitButtons(gen, serial, timeout, predicate)
    local untilT = now() + (timeout or CONFIG.Sell.DialogTimeout)
    while now() < untilT do
        if not aliveGen(gen) then return nil, "stale" end
        if serial ~= S.charSerial then return nil, "respawn" end
        local list = sellButtons()
        if predicate(list) then return list, "" end
        task.wait(0.08)
    end
    if not aliveGen(gen) then return nil, "stale" end
    return nil, "timeout"
end

function Seller.cappedFor(name)
    if not CONFIG.Sell.Enabled or type(name) ~= "string" then return nil end
    for itemName, cap in pairs(CONFIG.Sell.Caps) do
        if string.lower(itemName) == string.lower(name) then
            local count = sellCountTools(itemName)
            if count >= (tonumber(cap) or math.huge) then return itemName, count, cap end
            return nil
        end
    end
    return nil
end

local function sellBudgetWait(t)
    local kept = {}
    for _, ts in ipairs(C.saleTimes or {}) do if t - ts < 60 then kept[#kept + 1] = ts end end
    C.saleTimes = kept
    local max = math.max(1, math.floor(CONFIG.Sell.MaxPerMinute or 6))
    if #kept >= max then return kept[#kept - max + 1] + 60 - t end
    return 0
end

local function sellVimClick(gen, serial, button, ready, verifyTime)
    local okS, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
    if not okS or not VIM or type(safeGet(VIM, "SendMouseButtonEvent")) ~= "function" then return false, "VirtualInputManager недоступен" end
    local offsets = CONFIG.Sell.ClickOffsets or { { 0, 0 } }
    local lastWhy = "клик не изменил диалог"
    for idx, off in ipairs(offsets) do
        if not aliveGen(gen) then return false, "stale" end
        if serial ~= S.charSerial then return false, "respawn" end
        local offX, offY = tonumber(off[1]) or 0, tonumber(off[2]) or 0
        local x = math.floor(button.x + offX + 0.5)
        local y = math.floor(button.y + offY + 0.5)
        local okDown, downErr = pcall(function() VIM:SendMouseButtonEvent(x, y, 0, true, game, 1) end)
        task.wait(0.09)
        local okUp, upErr = pcall(function() VIM:SendMouseButtonEvent(x, y, 0, false, game, 1) end)
        logLine(string.format("seller click '%s' logical=%d,%d offset=%d,%d down=%s up=%s",
            tostring(button.text), x, y, offX, offY, tostring(okDown), tostring(okUp)))
        if not okDown or not okUp then lastWhy = tostring(downErr or upErr) end
        if CONFIG.Sell.Debug then print(string.format("[YBA-SELL] click '%s' at %d,%d offset=%d,%d ok=%s/%s", tostring(button.text), x, y, idx, tostring(okDown), tostring(okUp))) end
        -- Первая (калиброванная) попытка ждёт дольше: серверное зачисление денег может прийти с задержкой.
        local waitFor = idx == 1 and (verifyTime or 1.1) or math.min(0.9, verifyTime or 0.9)
        local untilT = now() + waitFor
        while now() < untilT do
            if not aliveGen(gen) then return false, "stale" end
            if serial ~= S.charSerial then return false, "respawn" end
            if ready() then return true, "" end
            task.wait(0.1)
        end
        if ready() then return true, "" end
    end
    return false, lastWhy
end

function Seller.sell(gen, world, serial, name, beforeCount, cap)
    local T = CONFIG.Sell
    if type(API.fire) ~= "function" then return false, "fireproximityprompt недоступен" end
    local okS, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
    if not okS or not VIM or type(safeGet(VIM, "SendMouseButtonEvent")) ~= "function" then return false, "VirtualInputManager недоступен" end
    if sellDialogueScreen() then return false, "открыт диалог; автопродажа не вмешивается" end
    while aliveGen(gen) do
        local waitFor = sellBudgetWait(now())
        if waitFor <= 0 then break end
        setStatus("Продажа: пауза частоты", fmt(waitFor) .. " с")
        task.wait(0.1)
    end
    if not aliveGen(gen) then return false, "stale" end
    local w, whyWorld = readWorld()
    if not w or w.character ~= world.character or serial ~= S.charSerial then return false, "respawn" end
    world = w
    local dialogues = Workspace:FindFirstChild("Dialogues")
    local merchant = dialogues and dialogues:FindFirstChild(T.MerchantName)
    local prompt
    if merchant then
        for _, d in ipairs(sellChildren(merchant)) do
            if isA(d, "ProximityPrompt") then prompt = d break end
        end
        if not prompt then
            local okD, desc = pcall(function() return merchant:GetDescendants() end)
            if okD and desc then for _, d in ipairs(desc) do if isA(d, "ProximityPrompt") then prompt = d break end end end
        end
    end
    if not prompt or safeGet(prompt, "Enabled") ~= true then
        return false, "торговец ShiftPlox/его prompt не найден или выключен"
    end
    local tool
    local pl = Players.LocalPlayer
    for _, container in ipairs({ pl:FindFirstChild("Backpack"), pl.Character }) do
        if not tool and container then
            for _, obj in ipairs(sellChildren(container)) do
                if isA(obj, "Tool") and safeGet(obj, "Name") == name then tool = obj break end
            end
        end
    end
    if not tool then return false, "Tool «" .. name .. "» не найден для экипировки" end
    local beforeMoney = sellReadMoney()
    local label = string.format("%s %d/%d", name, beforeCount, cap)
    setStatus("Лимит инвентаря: " .. label, "экипирую предмет для продажи торговцу")
    logLine("seller START " .. label .. " money=" .. tostring(beforeMoney))
    pcall(function() world.humanoid:UnequipTools() end)
    local okEq, eqErr = pcall(function() return world.humanoid:EquipTool(tool) end)
    local untilT = now() + (tonumber(T.EquipSettle) or 0.35)
    while aliveGen(gen) and now() < untilT do task.wait(0.035) end
    if not aliveGen(gen) then return false, "stale" end
    if serial ~= S.charSerial or not tool.Parent then return false, "respawn/предмет исчез при экипировке" end
    local held = nil
    for _, obj in ipairs(sellChildren(S.activeCharacter or world.character)) do if isA(obj, "Tool") then held = obj break end end
    if not held or held ~= tool then
        pcall(function() world.humanoid:UnequipTools() end)
        return false, "EquipTool не удерживает предмет: " .. tostring(eqErr or okEq)
    end
    local okFire, fireErr = pcall(API.fire, prompt)
    logLine("seller open merchant prompt ok=" .. tostring(okFire) .. " err=" .. tostring(fireErr))
    if not okFire then
        pcall(function() world.humanoid:UnequipTools() end)
        return false, "fireproximityprompt(merchant): " .. tostring(fireErr)
    end
    local function cleanup()
        if aliveGen(gen) and serial == S.charSerial and world.humanoid and parentOf(world.humanoid) then
            pcall(function() world.humanoid:UnequipTools() end)
        end
    end
    local function fail(why)
        cleanup()
        logLine("seller FAIL " .. label .. " why=" .. tostring(why))
        return false, why
    end
    -- 1. Приветствие: "I'd like to sell this..." (сортировка по видимому тексту).
    local list, whyWait = sellWaitButtons(gen, serial, T.DialogTimeout, function(l)
        return sellFindButton(l, { "sell this", "продать это" }) ~= nil
    end)
    if not list then return fail("меню продажи не открылось: " .. tostring(whyWait)) end
    local b1 = sellFindButton(list, { "sell this", "продать это" })
    local offerReady = function()
        if not aliveGen(gen) or serial ~= S.charSerial then return false end
        local l = sellButtons()
        return #l > 0 and sellFindButton(l, { "sell this", "продать это" }) == nil
    end
    local okClick, clickWhy = sellVimClick(gen, serial, b1, offerReady, 1.15)
    if not okClick then return fail("клик «продать это»: " .. tostring(clickWhy)) end
    -- 2. Предложение цены: верхняя кнопка «Deal.» / «Сделка.».
    local offer, whyOffer = sellWaitButtons(gen, serial, 3.5, function(l) return #l >= 1 and offerReady() end)
    if not offer then return fail("предложение цены не появилось: " .. tostring(whyOffer)) end
    local offerSig = sellButtonSig(offer)
    local b2 = offer[1]
    local quantityReady = function()
        if not aliveGen(gen) or serial ~= S.charSerial then return false end
        local l = sellButtons()
        if #l < 3 or sellButtonSig(l) == offerSig then return false end
        return sellFindButton(l, { "(1)", "one", "один" }) ~= nil or #l >= 4
    end
    okClick, clickWhy = sellVimClick(gen, serial, b2, quantityReady, 1.15)
    if not okClick then return fail("клик «сделка»: " .. tostring(clickWhy)) end
    -- 3. Количество: «all» = нижняя кнопка «Я продам ВСЁ это.», «one» = Один (1).
    local quantity, whyQty = sellWaitButtons(gen, serial, 3.5, quantityReady)
    if not quantity then return fail("меню количества не появилось: " .. tostring(whyQty)) end
    local b3
    if tostring(T.Quantity) == "one" then
        b3 = sellFindButton(quantity, { "(1)", "one", "один" })
    else
        b3 = quantity[#quantity]
    end
    if not b3 then return fail("кнопка нужного количества не найдена") end
    local beforeAfterCount = sellCountTools(name)
    local resultReady = function()
        if not aliveGen(gen) or serial ~= S.charSerial then return false end
        local afterCount = sellCountTools(name)
        local afterMoney = sellReadMoney()
        return afterCount < beforeAfterCount and afterMoney ~= nil and (beforeMoney == nil or afterMoney > beforeMoney)
    end
    okClick, clickWhy = sellVimClick(gen, serial, b3, resultReady, tonumber(T.ResultTimeout) or 4.0)
    if not okClick then return fail("подтверждение количества: " .. tostring(clickWhy)) end
    local afterCount = sellCountTools(name)
    local afterMoney = sellReadMoney()
    local removed = math.max(0, beforeAfterCount - afterCount)
    local gained = 0
    if beforeMoney and afterMoney then gained = math.max(0, afterMoney - beforeMoney) end
    C.salesCompleted = (C.salesCompleted or 0) + 1
    C.itemsSold = (C.itemsSold or 0) + removed
    C.moneyGained = (C.moneyGained or 0) + gained
    C.saleTimes = C.saleTimes or {}
    C.saleTimes[#C.saleTimes + 1] = now()
    cleanup()
    logLine(string.format("seller OK %s removed=%d money=%s->%s gained=%d", label, removed, tostring(beforeMoney), tostring(afterMoney), gained))
    setStatus(string.format("Продано: %s ×%d, +$%d", name, removed, gained),
        string.format("осталось %d; лимит освобождён, продолжаю поиск", afterCount))
    return true, string.format("removed=%d gained=%d", removed, gained)
end

-- ============================================================================
-- 12. ЕДИНЫЙ КОНТРОЛЛЕР. Один worker на generation; старые поколения не действуют.
-- ============================================================================
local function routeLength(route)
    local total, prev = 0, route.waypoints[1] and route.waypoints[1].pos
    for i = 2, #route.waypoints do
        local p = route.waypoints[i].pos
        if vector(prev) and vector(p) then total += vecDist(prev, p) end
        prev = p
    end
    return total
end

local function automaticCandidates(world, t)
    local list = collectCandidates(world)
    local filtered = {}
    for _, rec in ipairs(list) do
        local p = rec.instance
        local allowed = true
        if S.attempts[p] ~= nil then allowed = false end
        if (S.skipUntil and S.skipUntil[p] and t < S.skipUntil[p]) then allowed = false end
        if rec.distance > (CONFIG.MaxTargetDistance or 500) then allowed = false end
        if allowed then
            local isBad, badEntry = Routing.isBad(rec, t)
            if isBad then
                allowed = false
                S.routeSkipped = S.routeSkipped or {}
                if not S.routeSkipped[p] then
                    S.routeSkipped[p] = true
                    C.routesAvoided = (C.routesAvoided or 0) + 1
                    logLine(string.format("ROUTING skip item=%s at quarantined spot %s (%s), ещё %.0fs",
                        tostring(rec.name), tostring(badEntry.key), tostring(badEntry.reason), math.max(0, badEntry.untilT - t)))
                end
            end
        end
        if allowed then filtered[#filtered + 1] = rec end
    end
    table.sort(filtered, function(a, b)
        if a.distance ~= b.distance then return a.distance < b.distance end
        return tostring(a.instance) < tostring(b.instance)
    end)
    return filtered
end

-- Патруль — только перемещение к опорным областям и обычный локальный скан.
-- Он ничего не подбирает по координатам: найденная цель всегда живой Instance.
local function patrolMark(index, delay)
    S.patrolCooldown = S.patrolCooldown or {}
    S.patrolCooldown[index] = now() + delay
end

local function tryPatrol(gen, world, serial)
    if not CONFIG.Patrol.Enabled then
        setStatus("Нет подходящих целей — жду появления", "патруль отключён в CONFIG.Patrol.Enabled")
        return
    end
    local t = now()
    S.patrolCooldown = S.patrolCooldown or {}
    local bestIndex, bestAnchor, bestDist, nextWake = nil, nil, math.huge, math.huge
    for i, anchor in ipairs(PATROL_ANCHORS) do
        local untilT = S.patrolCooldown[i] or 0
        if t >= untilT then
            local d = flatDist(world.position, anchor.pos)
            if d < bestDist then bestIndex, bestAnchor, bestDist = i, anchor, d end
        elseif untilT < nextWake then
            nextWake = untilT
        end
    end
    if not bestAnchor then
        setStatus("Патруль: все области недавно пройдены", "пауза " .. fmt(math.max(0, nextWake - t)) .. " с")
        return
    end
    local rec = {
        isPatrol = true, pos = bestAnchor.pos, index = bestIndex,
        name = string.format("%s #%d", bestAnchor.label, bestIndex),
    }
    S.patrol = rec
    local nav, whyNav
    if CONFIG.TravelMode == "Teleport" then
        setStatus(string.format("Телепорт-патруль %d/%d", bestIndex, #PATROL_ANCHORS),
            "перенос к области для загрузки живых предметов; это не цель подбора")
        nav, whyNav = teleportToPoint(gen, rec, world, serial)
        if not aliveGen(gen) then S.patrol = nil; return end
        if nav == "arrived" then
            patrolMark(bestIndex, CONFIG.Patrol.RevisitDelay)
            C.patrolVisited = (C.patrolVisited or 0) + 1
            logLine("teleport patrol reached index=" .. tostring(bestIndex)
                .. " eligible=" .. tostring(#automaticCandidates(world, now())))
            S.patrol = nil
            setStatus(string.format("Область %d/%d пройдена; проверяю живые предметы", bestIndex, #PATROL_ANCHORS),
                "следующая область — только если рядом нет целей")
            return
        elseif nav == "respawn" then
            S.patrol = nil
            setStatus("Телепорт-патруль прерван сменой персонажа — жду", tostring(whyNav))
            return
        else
            patrolMark(bestIndex, CONFIG.Patrol.FailCooldown)
            C.patrolFailed = (C.patrolFailed or 0) + 1
            S.patrol = nil
            logLine("teleport patrol failed index=" .. tostring(bestIndex) .. " nav=" .. tostring(nav) .. " why=" .. tostring(whyNav))
            setStatus("Телепорт-патруль: область недоступна, беру следующую", tostring(whyNav))
            return
        end
    end
    local route, planWhy = computeRoute(world, rec, gen)
    if not aliveGen(gen) then
        if route then pcall(function() route.path:Destroy() end) end
        return
    end
    if not route then
        patrolMark(bestIndex, CONFIG.Patrol.FailCooldown)
        C.patrolFailed = (C.patrolFailed or 0) + 1
        S.patrol = nil
        logLine("patrol no route index=" .. tostring(bestIndex) .. " why=" .. tostring(planWhy))
        setStatus("Патруль: область недоступна, беру следующую", tostring(planWhy))
        return
    end
    S.route = route
    setStatus(string.format("Патруль %d/%d • до области %.0f studs", bestIndex, #PATROL_ANCHORS, bestDist),
        "ищу предметы; координаты опоры не являются целью")
    logLine("patrol route index=" .. tostring(bestIndex) .. " waypoints=" .. tostring(#route.waypoints)
        .. " straight=" .. fmt(bestDist))
    nav, whyNav = navigateTo(gen, rec, world, serial)
    if not aliveGen(gen) then destroyRoute(); return end
    S.patrol = nil
    if nav == "arrived" then
        patrolMark(bestIndex, CONFIG.Patrol.RevisitDelay)
        C.patrolVisited = (C.patrolVisited or 0) + 1
        logLine("patrol reached index=" .. tostring(bestIndex) .. " liveTargets=" .. tostring(#automaticCandidates(world, now())))
        setStatus(string.format("Область %d/%d пройдена; иду в следующую", bestIndex, #PATROL_ANCHORS), "живые предметы ищутся сканером")
    elseif nav == "preempt" then
        patrolMark(bestIndex, CONFIG.Patrol.PreemptCooldown)
        logLine("patrol preempted index=" .. tostring(bestIndex) .. " by live item")
        setStatus("Найден предмет во время патруля — переключаюсь", tostring(whyNav))
    elseif nav == "respawn" then
        setStatus("Патруль прерван сменой персонажа — жду", tostring(whyNav))
    else
        patrolMark(bestIndex, CONFIG.Patrol.FailCooldown)
        C.patrolFailed = (C.patrolFailed or 0) + 1
        logLine("patrol failed index=" .. tostring(bestIndex) .. " nav=" .. tostring(nav) .. " why=" .. tostring(whyNav))
        setStatus("Патруль: обхожу недоступную область", tostring(whyNav))
    end
end

local function workerCycle(gen)
    local world, whyWorld = readWorld()
    if not world then
        S.worldWhy = tostring(whyWorld or "неизвестно")
        if S.lastWorldLog ~= S.worldWhy then
            S.lastWorldLog = S.worldWhy
            logLine("waiting world: " .. S.worldWhy)
        end
        if S.boundChar or S.route then
            stopDrive(); destroyRoute()
            S.boundChar = nil; S.boundAt = 0
            logLine("world unavailable; drive stopped, waiting: " .. tostring(whyWorld))
        end
        setStatus("Жду загрузки мира: " .. tostring(whyWorld), tostring(whyWorld))
        return
    end
    S.worldWhy = nil
    S.lastWorldLog = nil
    local t = now()
    if S.boundChar ~= world.character or S.boundSerial ~= S.charSerial then
        stopDrive(); destroyRoute()
        S.target = nil; S.manualFor = nil; S.nextPickupAt = nil
        S.boundChar = world.character
        S.boundSerial = S.charSerial
        S.boundAt = t
        if S.hadBoundWorld then logLine("bound new character " .. tostring(world.character)) end
        S.hadBoundWorld = true
    end
    if t - S.boundAt < CONFIG.RespawnSettle then
        setStatus("Жду стабилизации персонажа", "после загрузки/респавна")
        return
    end
    -- Автопокупка Lucky Arrow: дешёвая проверка по кэшу; реальное открытие
    -- магазина происходит только когда выполнены все условия баланса и инвентаря.
    if Buyer then
        local okBuy, buyResult = xpcall(function() return Buyer.step(gen, world, S.charSerial) end, debug.traceback)
        if not aliveGen(gen) then return end
        if not okBuy then
            C.errors += 1
            C.luckyBuyFailures = (C.luckyBuyFailures or 0) + 1
            S.buyCooldownUntil = now() + (tonumber(CONFIG.AutoBuyLucky.RetryCooldown) or 20)
            S.lastBuyError = tostring(buyResult)
            logLine("autobuy error: " .. tostring(buyResult))
            setStatus("Ошибка автопокупки — продолжаю фарм", tostring(buyResult))
        elseif buyResult == true then
            return -- успешная покупка уже закрыла магазин; продолжаем обычный цикл
        end
    end
    if S.nextPickupAt and t < S.nextPickupAt then
        setStatus("Пауза после результата", fmt(S.nextPickupAt - t) .. " с")
        return
    end
    if not API.fire or type(API.fire) ~= "function" then
        stopDrive(); destroyRoute()
        C.unavailable += 1
        setStatus("Подбор недоступен: нет fireproximityprompt", "доступен только скан/диагностика")
        return
    end
    local serial = S.charSerial
    local rec = nil
    if S.manualFor then
        rec = S.manualFor
        local att = S.attempts[rec.instance]
        if not att then
            S.manualFor = nil; setStatus("Повтор отменён: нет истории попытки"); return
        end
        if att.count >= CONFIG.MaxManualAttempts then
            S.manualFor = nil; setStatus("Лимит ручных попыток для этого объекта исчерпан", "до " .. tostring(CONFIG.MaxManualAttempts)); return
        end
        if t < (S.manualReadyAt or 0) or (att.retryAt and t < att.retryAt) then
            local untilT = math.max(S.manualReadyAt or 0, att.retryAt or 0)
            setStatus("Пауза перед ручным повтором", fmt(untilT - t) .. " с")
            return
        end
        local okAtt, whyAtt = validPromptInstance(rec)
        if not okAtt then
            S.manualFor = nil
            setStatus("Тот же объект больше не в игре; повтор не отправлен", tostring(whyAtt))
            return
        end
        local okCfg, whyCfg = promptConfigCheck(rec)
        if not okCfg then
            S.manualFor = nil
            setStatus("Объект сейчас не готов к повтору", tostring(whyCfg))
            return
        end
        S.target = rec
        if not pickupReady(rec, world, true) and CONFIG.TravelMode ~= "Teleport" then
            local route, planWhy = computeRoute(world, rec, gen)
            if not aliveGen(gen) then if route then pcall(function() route.path:Destroy() end) end; return end
            if not route then
                S.manualFor = nil; S.target = nil
                S.skipUntil = S.skipUntil or {}
                S.skipUntil[rec.instance] = now() + CONFIG.UnreachableCooldown
                setStatus("Повтор отменён: путь не найден", tostring(planWhy))
                return
            end
            S.route = route
        end
    else
        local candidates = automaticCandidates(world, t)
        if #candidates == 0 then
            local total = 0
            for _ in pairs(S.seen) do total += 1 end
            if S.saleBlockedUntil and now() < S.saleBlockedUntil then
                setStatus("Лимит инвентаря; продажа не подтверждена", tostring(S.saleFailReason or "повтор позже"))
                return
            end
            tryPatrol(gen, world, serial)
            return
        end
        local immediate = nil
        for _, cand in ipairs(candidates) do
            if pickupReady(cand, world, true) then immediate = cand; break end
        end
        if immediate then
            rec = immediate
        elseif CONFIG.TravelMode == "Teleport" then
            -- В режиме телепорта не нужен обход стен: выбираем ближайшую подходящую
            -- живую цель; доступность пола и дистанцию проверит доставка/подбор.
            rec = candidates[1]
        else
            local best, bestLen, bestRoute, lastWhy = nil, math.huge, nil, ""
            local tried = 0
            for _, cand in ipairs(candidates) do
                if tried >= (CONFIG.MaxPathTries or 3) then break end
                if not aliveGen(gen) then break end
                tried += 1
                local route, planWhy = computeRoute(world, cand, gen)
                if not aliveGen(gen) then
                    if route then pcall(function() route.path:Destroy() end) end
                    return
                end
                if route then
                    local len = routeLength(route)
                    if len < bestLen then
                        if bestRoute then pcall(function() bestRoute.path:Destroy() end) end
                        best, bestLen, bestRoute = cand, len, route
                    else
                        pcall(function() route.path:Destroy() end)
                    end
                else
                    lastWhy = tostring(planWhy)
                    S.skipUntil = S.skipUntil or {}
                    S.skipUntil[cand.instance] = now() + CONFIG.UnreachableCooldown
                    C.skipped += 1
                    logLine("no route item=" .. tostring(cand.name) .. " why=" .. tostring(planWhy))
                end
            end
            if not best then
                tryPatrol(gen, world, serial)
                return
            end
            rec, S.route = best, bestRoute
        end
    end
    if not aliveGen(gen) then destroyRoute(); return end
    if not rec.isPatrol then
        local capName, capCount, cap = Seller.cappedFor(rec.name)
        if capName then
            local tNow = now()
            if not CONFIG.Sell.Enabled then
                S.skipUntil = S.skipUntil or {}
                S.skipUntil[rec.instance] = tNow + CONFIG.Sell.RetryCooldown
                setStatus("Лимит инвентаря: " .. string.format("%s %d/%d", capName, capCount, cap),
                    "автопродажа выключена в CONFIG.Sell.Enabled; заявка не отправляется")
                return
            end
            if S.saleBlockedUntil and tNow < S.saleBlockedUntil then
                S.skipUntil = S.skipUntil or {}
                S.skipUntil[rec.instance] = tNow + CONFIG.Sell.RetryCooldown
                setStatus("Лимит инвентаря: " .. string.format("%s %d/%d", capName, capCount, cap),
                    "продажа на паузе: " .. tostring(S.saleFailReason or "повтор позже"))
                return
            end
            S.target = rec
            local sold, sellInfo = Seller.sell(gen, world, serial, capName, capCount, cap)
            if not aliveGen(gen) then destroyRoute(); S.target = nil; return end
            if sold then
                S.target = nil; S.manualFor = nil
                return -- следующий цикл заново проверит живой предмет и его инвентарь
            end
            C.salesFailed = (C.salesFailed or 0) + 1
            S.saleFailReason = tostring(sellInfo)
            S.saleBlockedUntil = now() + (CONFIG.Sell.RetryCooldown or 25)
            S.skipUntil = S.skipUntil or {}
            S.skipUntil[rec.instance] = S.saleBlockedUntil
            S.target = nil; S.manualFor = nil
            logLine("seller unavailable item=" .. tostring(rec.name) .. " why=" .. tostring(sellInfo))
            setStatus("Лимит " .. string.format("%s %d/%d", capName, capCount, cap) .. "; продажа не подтверждена", tostring(sellInfo))
            return
        end
    end
    S.target = rec
    local nav, navWhy
    if CONFIG.TravelMode == "Teleport" then
        setStatus("Телепорт к «" .. tostring(rec.name) .. "»", "CFrame+Anchored; экспериментальный чит-режим")
        nav, navWhy = teleportToPoint(gen, rec, world, serial)
    else
        nav, navWhy = navigateTo(gen, rec, world, serial)
    end
    if not aliveGen(gen) then destroyRoute(); return end
    if nav == "respawn" then
        stopDrive(); destroyRoute(); S.target = nil
        setStatus("Персонаж сменился/пропал — жду", tostring(navWhy))
        return
    elseif nav == "lost" then
        destroyRoute(); S.target = nil; S.manualFor = nil
        C.visibilityLost += 1
        S.skipUntil = S.skipUntil or {}
        S.skipUntil[rec.instance] = now() + 1.0
        logLine("target lost before request item=" .. tostring(rec.name) .. " why=" .. tostring(navWhy))
        setStatus("Предмет исчез до подбора — ищу другой", tostring(navWhy))
        return
    elseif nav ~= "arrived" then
        destroyRoute()
        S.skipUntil = S.skipUntil or {}
        S.skipUntil[rec.instance] = now() + CONFIG.UnreachableCooldown
        S.target = nil; S.manualFor = nil
        C.skipped += 1
        logLine("route failed item=" .. tostring(rec.name) .. " why=" .. tostring(navWhy))
        setStatus("Не смог штатно дойти — пропускаю", tostring(navWhy))
        return
    end
    -- После прибытия ещё раз проверяем реальные координаты/опору/видимость.
    local ready, info
    for _ = 1, 18 do
        local w2, why2 = readWorld()
        if not w2 or serial ~= S.charSerial then
            S.target = nil; return
        end
        ready, info = pickupReady(rec, w2, true)
        if ready then world = w2; break end
        local text = tostring(info)
        if not string.find(text, "опору", 1, true) then break end
        task.wait(0.05)
        if not aliveGen(gen) then return end
    end
    if not ready then
        abandonTarget("На месте взаимодействие не проходит: " .. tostring(info), CONFIG.UnreachableCooldown)
        return
    end
    attemptAndVerify(gen, rec, world, serial)
end

local function workerMain(gen)
    local consecutiveErrors = 0
    while aliveGen(gen) do
        local ok, err = xpcall(function() workerCycle(gen) end, debug.traceback)
        if not aliveGen(gen) then break end
        if not ok then
            C.errors += 1
            consecutiveErrors += 1
            logLine("worker error: " .. tostring(err))
            stopTeleportHold("worker error")
            stopDrive(); destroyRoute()
            abandonInFlight("error")
            S.target = nil; S.manualFor = nil
            setStatus("Ошибка шага остановила действие", tostring(err))
            if consecutiveErrors >= 3 then
                S.running = false
                setStatus("Остановлено после повторных ошибок — нужна диагностика", tostring(err))
                break
            end
            task.wait(0.4)
        else
            consecutiveErrors = 0
        end
        if not aliveGen(gen) then break end
        task.wait(CONFIG.StepSleep)
    end
    if S.generation == gen then
        stopTeleportHold("worker exit")
        stopDrive()
        S.running = false
    end
end

local startWorker
function startWorker(viaAuto)
    if S.destroyed then return false, "скрипт выгружен" end
    if S.running then
        setStatus("Уже запущен", "повторный Старт проигнорирован")
        return false, "already running"
    end
    if type(API.fire) ~= "function" then
        C.unavailable += 1
        logLine("fireproximityprompt unavailable; no requests are sent")
        setStatus("Метод подбора недоступен: нет fireproximityprompt", "доступен только скан; предметы НЕ считаются собранными")
        return false, "fireproximityprompt unavailable"
    end
    S.generation += 1
    local gen = S.generation
    S.runSerial += 1
    S.running = true
    S.paused = false
    S.autoArmed = false
    S.autoStartReadySince = nil
    S.autoLaunching = false
    S.autoStartedByAuto = viaAuto == true
    if viaAuto then
        logLine("AUTO-START gen=" .. tostring(gen) .. " autoStartDelay=" .. tostring(CONFIG.AutoStart.Delay))
    end
    S.target = nil
    destroyRoute()
    logLine("START gen=" .. tostring(gen) .. " api=available level=" .. tostring(C.level))
    setStatus("Поиск доступных предметов", "штатный темп")
    S.worker = task.spawn(function() workerMain(gen) end)
    return true, "started"
end

local function pauseWorker()
    if not S.running then
        setStatus("Пауза", "контроллер уже остановлен")
        return false
    end
    S.generation += 1
    S.running = false
    S.paused = true
    S.autoArmed = false
    S.autoStartReadySince = nil
    S.autoStartedByAuto = false
    stopTeleportHold("pause")
    stopDrive(); destroyRoute()
    abandonInFlight("paused")
    S.target = nil; S.manualFor = nil; S.plan = nil
    logLine("PAUSE gen=" .. tostring(S.generation) .. " all pending actions canceled")
    setStatus("Пауза — действие остановлено", "история/квота сохранены; Старт продолжит с новым поколением")
    return true
end

local function stopWorker()
    local was = S.running
    S.generation += 1
    S.running = false
    S.paused = false
    S.autoArmed = false
    S.autoStartReadySince = nil
    S.autoStartedByAuto = false
    stopTeleportHold("stop")
    stopDrive(); destroyRoute()
    abandonInFlight("stop")
    S.target = nil; S.manualFor = nil; S.plan = nil; S.nextPickupAt = nil
    if was then logLine("STOP gen=" .. tostring(S.generation)) end
    setStatus("Стоп — контроллер остановлен", "квота сохранена; ручной Старт начинает новое поколение")
    if saveLog then pcall(saveLog) end
    return true
end

function requestRepeat()
    if S.destroyed then return false, "destroyed" end
    local rec = S.target
    if not rec then
        rec = S.lastAttemptRec
    end
    if rec and (not S.attempts[rec.instance]) then rec = nil end
    if not rec or not rec.instance or not descOf(rec.instance, Workspace) then
        setStatus("Повтор недоступен: того же объекта уже нет в мире")
        return false, "no instance"
    end
    local att = S.attempts[rec.instance]
    if not att or att.count < 1 then
        setStatus("Повтор недоступен: основной заявки ещё не было")
        return false, "no attempt"
    end
    if S.inFlight == att or att.state == "calling" or att.state == "verifying" then
        setStatus("Повтор недоступен: ответ по объекту ещё не определён")
        return false, "in flight"
    end
    if att.count >= CONFIG.MaxManualAttempts then
        setStatus("Лимит ручных попыток исчерпан", "этот Instance больше не трогаю")
        return false, "attempt limit"
    end
    local ok, why = validPromptInstance(rec)
    if not ok then setStatus("Повтор только того же Instance: объекта нет", tostring(why)); return false, why end
    local okCfg, whyCfg = promptConfigCheck(rec)
    if not okCfg then setStatus("Объект сейчас неактивен", tostring(whyCfg)); return false, whyCfg end
    if type(API.fire) ~= "function" then setStatus("Метод подбора недоступен", "ручной повтор невозможен"); return false, "unavailable" end
    local t = now()
    local waitUntil = math.max(t, (att.retryAt or t), Rate.nextAllowed(t))
    local extraBackoff = math.max(0, waitUntil - t)
    if att.sentAt and Rate.nextAllowed(t) > t then end
    S.manualFor = rec
    S.manualReadyAt = t + extraBackoff
    logLine("manual repeat requested item=" .. tostring(rec.name) .. " attempt=" .. tostring(att.count + 1) .. " wait=" .. fmt(extraBackoff))
    if not S.running then startWorker() end
    setStatus("Ручной повтор запланирован", fmt(extraBackoff) .. " с")
    return true, extraBackoff
end

-- ============================================================================
-- 12b. АВТО-ВХОД И АВТОЗАПУСК (v3.5)
-- AutoPlay: находит штатную кнопку Play в главном меню YBA и нажимает её.
-- AutoStart: после реальной загрузки персонажа запускает тот же worker, что и
-- кнопка «Старт». Ручные Пауза/Стоп отключают автозапуск до перезагрузки скрипта.
-- ============================================================================
local function autoPlayerGui()
    local pl = Players.LocalPlayer
    return pl and findClass(pl, "PlayerGui") or nil
end

local function autoPrint(msg)
    local text = tostring(msg)
    logLine("AUTO " .. text)
    print("[YBA-AUTO] " .. text)
end

local function autoCleanLabel(s)
    local x = string.lower(tostring(s or ""))
    x = string.gsub(x, "%s+", " ")
    x = string.gsub(x, "^%s+", "")
    x = string.gsub(x, "%s+$", "")
    x = string.gsub(x, "[%p]+$", "")
    return x
end

local function autoIsPlayLabel(label)
    local s = autoCleanLabel(label)
    return s == "play" or s == "play game" or s == "play now" or s == "playbutton"
        or s == "играть" or s == "играть сейчас" or s == "начать игру"
end

local function autoShownInGui(obj, gui)
    local cur = obj
    local screen = nil
    while cur and cur ~= gui do
        if isA(cur, "GuiObject") and safeGet(cur, "Visible") == false then return false, nil end
        if classOf(cur) == "ScreenGui" then screen = cur end
        cur = parentOf(cur)
    end
    if cur ~= gui or screen == nil then return false, nil end
    if safeGet(screen, "Enabled") == false then return false, screen end
    return true, screen
end

local function autoNearestButton(obj, screen)
    local cur = obj
    while cur and cur ~= screen do
        if isA(cur, "GuiButton") then return cur end
        cur = parentOf(cur)
    end
    return nil
end

local function autoMainHudEnabled(gui)
    local main = findFirst(gui, "MainHUD")
    if not main then return false end
    return safeGet(main, "Enabled") ~= false
end

-- Ищем кнопку Play по всему PlayerGui, а не только в одном предположенном
-- контейнере: в актуальном меню YBA подпись/кнопка может лежать в другом
-- ScreenGui. Кандидатом может быть GuiButton либо видимая подпись Play
-- (ближайший GuiButton-предок, если он есть).
local function autoCollectPlayCandidates(gui)
    local out = {}
    if not gui then return out end
    local okD, list = pcall(function() return gui:GetDescendants() end)
    if not okD or type(list) ~= "table" then return out end
    local seen = {}
    for _, d in ipairs(list) do
        if isA(d, "GuiObject") then
            local nm, txt = safeGet(d, "Name"), safeGet(d, "Text")
            if autoIsPlayLabel(nm) or autoIsPlayLabel(txt) then
                local shown, screen = autoShownInGui(d, gui)
                if shown and screen and safeGet(screen, "Name") ~= "YbaItemScoutPanel" then
                    local button = autoNearestButton(d, screen)
                    local target = button or d
                    if not seen[target] then
                        local ap, as = safeGet(target, "AbsolutePosition"), safeGet(target, "AbsoluteSize")
                        local okP, px, py = pcall(function() return ap.X, ap.Y end)
                        local okS, sx, sy = pcall(function() return as.X, as.Y end)
                        if okP and okS and finite(px) and finite(py) and finite(sx) and finite(sy) and sx > 0 and sy > 0 then
                            seen[target] = true
                            local priority = (button and 200 or 100) + ((autoIsPlayLabel(nm) or autoIsPlayLabel(txt)) and 10 or 0)
                            out[#out + 1] = {
                                object = target, labelObject = d, screen = screen, isButton = button ~= nil,
                                name = tostring(nm or ""), text = tostring(txt or ""), className = classOf(target),
                                x = px, y = py, w = sx, h = sy, priority = priority,
                                path = tostring(safeGet(target, "GetFullName") and target:GetFullName() or target),
                            }
                        end
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.priority ~= b.priority then return a.priority > b.priority end
        local aa, bb = a.w * a.h, b.w * b.h
        if aa ~= bb then return aa > bb end
        return a.path < b.path
    end)
    return out
end

local function autoProbePlayGui(gui)
    if not CONFIG.AutoPlay.Debug or not gui then return end
    pcall(function()
        local names = {}
        for _, g in ipairs(childrenOf(gui)) do
            if classOf(g) == "ScreenGui" then
                names[#names + 1] = tostring(safeGet(g, "Name")) .. "=" .. tostring(safeGet(g, "Enabled") ~= false)
            end
        end
        print("[YBA-AUTO][probe] screens " .. table.concat(names, " | "))
        local ls, ls1, hud = findFirst(gui, "LoadingScreen"), findFirst(gui, "LoadingScreen1"), findFirst(gui, "MainHUD")
        print(string.format("[YBA-AUTO][probe] LoadingScreen=%s LoadingScreen1=%s MainHUD=%s",
            ls and tostring(safeGet(ls, "Enabled")) or "nil",
            ls1 and tostring(safeGet(ls1, "Enabled")) or "nil",
            hud and tostring(safeGet(hud, "Enabled")) or "nil"))
        local okD, all = pcall(function() return gui:GetDescendants() end)
        if not okD or type(all) ~= "table" then return end
        local shownCount = 0
        for _, d in ipairs(all) do
            if isA(d, "GuiObject") then
                local nm, txt = safeGet(d, "Name"), safeGet(d, "Text")
                if autoIsPlayLabel(nm) or autoIsPlayLabel(txt) then
                    local shown, screen = autoShownInGui(d, gui)
                    local ap, as = safeGet(d, "AbsolutePosition"), safeGet(d, "AbsoluteSize")
                    local okP, px, py = pcall(function() return ap.X, ap.Y end)
                    local okS, sx, sy = pcall(function() return as.X, as.Y end)
                    local path = d:GetFullName():gsub("^Players%.[^%.]+%.PlayerGui%.", "")
                    print(string.format("[YBA-AUTO][probe] playlike class=%s path=%s text=%q shown=%s screen=%s pos=%s,%s size=%s,%s active=%s",
                        classOf(d), path, tostring(txt or ""), tostring(shown),
                        tostring(screen and safeGet(screen, "Name") or "-"),
                        tostring(okP and px or "?"), tostring(okP and py or "?"),
                        tostring(okS and sx or "?"), tostring(okS and sy or "?"), tostring(safeGet(d, "Active"))))
                    if shown then shownCount += 1 end
                    if shownCount >= 16 then break end
                end
            end
        end
    end)
end

-- Дешёвая проверка известного пути главного меню без обхода дерева GUI.
local function autoDirectPlayCandidate(gui, ls)
    if not ls then return nil end
    local frames = ls:FindFirstChild("Frames")
    local main = frames and frames:FindFirstChild("Main")
    local obj = main and main:FindFirstChild("Play")
    if not obj or not isA(obj, "GuiObject") then return nil end
    local shown, screen = autoShownInGui(obj, gui)
    if not shown or not screen then return nil end
    local ap, as = safeGet(obj, "AbsolutePosition"), safeGet(obj, "AbsoluteSize")
    local okP, px, py = pcall(function() return ap.X, ap.Y end)
    local okS, sx, sy = pcall(function() return as.X, as.Y end)
    if not (okP and okS and finite(px) and finite(py) and finite(sx) and finite(sy) and sx > 0 and sy > 0) then return nil end
    local okPath, fullPath = pcall(function() return obj:GetFullName() end)
    return {
        object = obj, labelObject = obj, screen = screen, isButton = isA(obj, "GuiButton"),
        name = tostring(safeGet(obj, "Name") or ""), text = tostring(safeGet(obj, "Text") or ""),
        className = classOf(obj), x = px, y = py, w = sx, h = sy, priority = 210,
        path = okPath and tostring(fullPath) or "LoadingScreen.Frames.Main.Play",
    }
end

local function autoFindMenu(gui)
    gui = gui or autoPlayerGui()
    if not gui then return nil, nil, false, {}, false end
    local hud = autoMainHudEnabled(gui)
    local ls, ls1 = findFirst(gui, "LoadingScreen"), findFirst(gui, "LoadingScreen1")
    -- В YBA при запуске два экрана: сначала LoadingScreen1 «Загрузка ресурсов»
    -- поверх ещё не готового меню. Пока он активен и HUD ещё не показан, Play
    -- не нажимаем: под ним может быть только фоновый кадр меню.
    local assetsLoading = ls1 ~= nil and safeGet(ls1, "Enabled") ~= false and not hud
    if assetsLoading then return nil, ls1, true, {}, true end
    local loadingActive = ls ~= nil and safeGet(ls, "Enabled") ~= false
    -- В игре (HUD включён, LoadingScreen выключен) вообще не трогаем дерево GUI.
    if not loadingActive and hud then
        S.autoNextFallbackScanAt = -math.huge
        return nil, ls, false, {}, false
    end
    -- Основной путь: прямое обращение к кнопке главного меню, O(1) без GetDescendants.
    if loadingActive and not hud then
        local direct = autoDirectPlayCandidate(gui, ls)
        if direct then return direct, ls, true, { direct }, false end
    end
    -- Резервный широкий поиск — только если прямой путь не сработал и не чаще
    -- одного раза в 2 секунды (а не каждый Heartbeat!).
    local t = now()
    if not hud and t >= (S.autoNextFallbackScanAt or -math.huge) then
        S.autoNextFallbackScanAt = t + 2.0
        local candidates = autoCollectPlayCandidates(gui)
        if #candidates > 0 then
            if loadingActive or not hud then return candidates[1], ls or ls1, true, candidates, false end
        end
    end
    if loadingActive and not hud then return nil, ls, true, {}, false end
    return nil, ls, false, {}, false
end

local function autoResolveApis()
    if API.autoResolved then return end
    API.autoResolved = true
    local function pick(name)
        local v = nil
        if type(rawget) == "function" and type(getfenv) == "function" then
            local ok, t = pcall(function() return rawget(getfenv(), name) end)
            if ok and type(t) == "function" then v = t end
        end
        if not v and ENV then
            local ok, t = pcall(function() return rawget(ENV, name) end)
            if ok and type(t) == "function" then v = t end
        end
        return v
    end
    API.firesignal = pick("firesignal")
    local ok, vim = pcall(function() return game:GetService("VirtualInputManager") end)
    if ok and vim then API.vim = vim end
end

local function autoTryFireSignal(candidate, sigName)
    if type(API.firesignal) ~= "function" then
        autoPrint("firesignal недоступен")
        return false, "firesignal недоступен"
    end
    local target = candidate.object
    local sig = safeGet(target, sigName)
    if sig == nil then
        autoPrint(string.format("firesignal %s: у %s (%s) нет такого сигнала", tostring(sigName), candidate.className, candidate.path))
        return false, "у объекта нет сигнала " .. tostring(sigName)
    end
    local ok, err = pcall(API.firesignal, sig)
    S.autoLastMethod = "firesignal:" .. tostring(sigName)
    autoPrint(string.format("firesignal %s on %s ok=%s err=%s", tostring(sigName), candidate.path, tostring(ok), tostring(err)))
    return ok, tostring(err)
end

local function autoVimClick(candidate)
    local vim = API.vim
    if not vim or type(safeGet(vim, "SendMouseButtonEvent")) ~= "function" then
        autoPrint("VirtualInputManager недоступен")
        return false, "VirtualInputManager недоступен"
    end
    local x, y
    if finite(candidate.x) and finite(candidate.y) and finite(candidate.w) and finite(candidate.h) then
        local off = CONFIG.AutoPlay.VimOffset or { 0, 0 }
        x = math.floor(candidate.x + candidate.w / 2 + (tonumber(off[1]) or 0) + 0.5)
        y = math.floor(candidate.y + candidate.h / 2 + (tonumber(off[2]) or 0) + 0.5)
    else
        local fb = CONFIG.AutoPlay.FallbackLogical or { 193, 433 }
        x, y = math.floor(fb[1]), math.floor(fb[2])
    end
    S.autoClickPending = true
    S.autoLastMethod = string.format("vim:%d,%d", x, y)
    task.spawn(function()
        local okD, errD = pcall(function() vim:SendMouseButtonEvent(x, y, 0, true, game, 1) end)
        task.wait(0.09)
        local okU, errU = pcall(function() vim:SendMouseButtonEvent(x, y, 0, false, game, 1) end)
        S.autoClickPending = false
        S.autoLastAttemptAt = now()
        autoPrint(string.format("VIM click x=%d y=%d down=%s up=%s err=%s", x, y, tostring(okD), tostring(okU), tostring(errD or errU)))
    end)
    return true, "vim"
end

local function autoViewport()
    local cam = Workspace.CurrentCamera
    local vs = cam and safeGet(cam, "ViewportSize") or nil
    local okV, vw, vh = pcall(function() return vs.X, vs.Y end)
    if okV and finite(vw) and finite(vh) and vw > 0 and vh > 0 then return vw, vh end
    return 1066, 600
end

-- Мягкий пропуск экрана «Загрузка ресурсов»: обычный клик по подсказке
-- «Нажмите, чтобы пропустить». Проверено на MuMu: точка (0.75, 0.888)
-- viewport (800, 533 логических → 1200, 800 физических) закрывает загрузку.
local function autoVimSkipClick()
    local vim = API.vim
    if not vim or type(safeGet(vim, "SendMouseButtonEvent")) ~= "function" then return false, "VirtualInputManager недоступен" end
    local vw, vh = autoViewport()
    local frac = CONFIG.AutoSkip.ScreenPoint or { 0.75, 0.888 }
    local x = math.floor((tonumber(frac[1]) or 0.75) * vw + 0.5)
    local y = math.floor((tonumber(frac[2]) or 0.888) * vh + 0.5)
    S.autoClickPending = true
    S.autoSkipLastAt = now()
    task.spawn(function()
        local okD, errD = pcall(function() vim:SendMouseButtonEvent(x, y, 0, true, game, 1) end)
        task.wait(0.09)
        local okU, errU = pcall(function() vim:SendMouseButtonEvent(x, y, 0, false, game, 1) end)
        S.autoClickPending = false
        S.autoSkipLastAt = now()
        autoPrint(string.format("SKIP LoadingScreen1: VIM click x=%d y=%d viewport=%dx%d down=%s up=%s err=%s",
            x, y, math.floor(vw), math.floor(vh), tostring(okD), tostring(okU), tostring(errD or errU)))
    end)
    return true, "skip"
end

local function autoController(world)
    if S.destroyed then return end
    -- Троттлинг: не чаще ~7 раз/с в меню и ~2.5 раз/с в игре. Раньше тяжёлый
    -- поиск по всему PlayerGui выполнялся каждый Heartbeat и ронял FPS.
    local t = now()
    local lastPoll = S.autoLastPollAt
    if lastPoll ~= nil then
        local fast = S.autoMenuActive == true or S.autoArmed == true or S.autoClickPending == true or S.autoMenuSince ~= nil
        local interval = fast and 0.15 or 0.4
        if t - lastPoll < interval then return end
    end
    S.autoLastPollAt = t
    local autoCfg, playCfg = CONFIG.AutoStart, CONFIG.AutoPlay
    local play, loadingScreen, menuActive, playCandidates, assetsLoading = autoFindMenu()
    S.autoMenuActive = menuActive == true

    if menuActive then
        S.autoStartReadySince = nil
        if assetsLoading then
            -- Экран 1: «Загрузка ресурсов». Даём ему появиться и мягко пропускаем,
            -- не трогая Play, пока он перекрыт.
            local skip = CONFIG.AutoSkip or {}
            if skip.Enabled ~= false and playCfg.Enabled then
                autoResolveApis()
                if S.autoSkipSince == nil then
                    S.autoSkipSince = t
                    S.autoSkipAttempts = 0
                    S.autoSkipLastAt = -math.huge
                    autoPrint("вижу экран «Загрузка ресурсов» (LoadingScreen1); готовлю пропуск")
                end
                if not S.autoClickPending then
                    local maxSkip = math.max(0, math.floor(tonumber(skip.MaxAttempts) or 4))
                    local firstDelay = math.max(0, tonumber(skip.Delay) or 2.0)
                    local retryAfter = math.max(0.5, tonumber(skip.RetryDelay) or 3.0)
                    local due = t - S.autoSkipSince >= firstDelay
                        and (S.autoSkipAttempts == 0 or t - S.autoSkipLastAt >= retryAfter)
                    if due and S.autoSkipAttempts < maxSkip then
                        S.autoSkipAttempts = S.autoSkipAttempts + 1
                        local okSkip, whySkip = autoVimSkipClick()
                        autoPrint(string.format("пропуск загрузки ресурсов: попытка %d/%d %s",
                            S.autoSkipAttempts, maxSkip, okSkip and "VIM click отправлен" or ("ошибка: " .. tostring(whySkip))))
                    end
                end
            end
            if not S.running and not S.autoExhausted then
                local detail = "жду завершения загрузки"
                if (CONFIG.AutoSkip or {}).Enabled ~= false and (S.autoSkipAttempts or 0) > 0 then
                    detail = "экран «Загрузка ресурсов» · пропускаю"
                elseif (CONFIG.AutoSkip or {}).Enabled ~= false then
                    detail = "экран «Загрузка ресурсов» · готовлю пропуск"
                end
                setStatus("YBA: загрузка ресурсов", detail)
            end
            return
        end
        if S.autoSkipSince ~= nil then
            autoPrint("экран «Загрузка ресурсов» закрыт; жду главное меню с кнопкой Play")
            S.autoSkipSince = nil
            S.autoSkipAttempts = 0
        end
        if playCfg.Enabled then
            if not play then
                if not S.autoLoadingLogged then
                    S.autoLoadingLogged = true
                    autoPrint(string.format("жду Play: экран загрузки/меню ещё открыт (%s), подходящей видимой кнопки пока нет",
                        tostring(safeGet(loadingScreen, "Name") or "?")))
                    autoProbePlayGui(autoPlayerGui())
                end
                if not S.running and not S.autoExhausted then
                    setStatus("YBA: главное меню загружается", "Авто-Play ждёт кнопку «Play»")
                end
                return
            end
            if S.autoMenuSince == nil then
                S.autoMenuSince = t
                S.autoLoadingLogged = false
                S.autoMenuAttempts = 0
                S.autoExhausted = false
                S.autoLastAttemptAt = -math.huge
                autoPrint(string.format("найдена кнопка Play: candidates=%d chosen=%s class=%s button=%s pos=%.1f,%.1f size=%.1f,%.1f text=%q",
                    #playCandidates, play.path, play.className, tostring(play.isButton), play.x, play.y, play.w, play.h, play.text))
                for i = 2, math.min(#playCandidates, 5) do
                    local c = playCandidates[i]
                    autoPrint(string.format("ещё кандидат #%d: %s class=%s button=%s pos=%.1f,%.1f size=%.1f,%.1f text=%q",
                        i, c.path, c.className, tostring(c.isButton), c.x, c.y, c.w, c.h, c.text))
                end
                autoProbePlayGui(autoPlayerGui())
            end
            if t - S.autoMenuSince < (tonumber(playCfg.MenuSettle) or 0.8) then
                setStatus("Главное меню YBA", "Авто-Play приготовился нажать «Play»")
                return
            end
            if S.autoClickPending then return end
            if S.autoExhausted then
                setStatus("Авто-Play не сработал", "нажмите Play вручную; после входа фарм запустится сам")
                return
            end
            autoResolveApis()
            local sigList = playCfg.UseFiresignal ~= false and type(API.firesignal) == "function" and type(playCfg.Signals) == "table" and playCfg.Signals or {}
            local sigCount = play.isButton and #sigList or 0
            local canVim = playCfg.UseVimFallback ~= false and API.vim ~= nil
            local cycle = sigCount + (canVim and 1 or 0)
            if cycle <= 0 then
                S.autoExhausted = true
                autoPrint(string.format("нечем нажать Play: firesignal=%s button=%s vim=%s",
                    type(API.firesignal), tostring(play.isButton), tostring(API.vim ~= nil)))
                setStatus("Авто-Play недоступен", "нажмите «Play» вручную; после входа фарм запустится сам")
                return
            end
            local maxAttempts = math.max(1, math.floor(tonumber(playCfg.MaxAttempts) or 8))
            local retryDelay = tonumber(playCfg.RetryDelay) or 2.2
            if S.autoMenuAttempts >= maxAttempts then
                if t - S.autoLastAttemptAt >= retryDelay then
                    S.autoExhausted = true
                    autoPrint("попытки исчерпаны attempts=" .. tostring(S.autoMenuAttempts))
                    setStatus("Авто-Play не сработал", "нажмите Play вручную; после входа фарм запустится сам")
                end
                return
            end
            if S.autoMenuAttempts > 0 and t - S.autoLastAttemptAt < retryDelay then return end
            local attemptIndex = S.autoMenuAttempts + 1
            S.autoMenuAttempts = attemptIndex
            S.autoAttemptsTotal = (S.autoAttemptsTotal or 0) + 1
            S.autoLastAttemptAt = t
            local step = ((attemptIndex - 1) % cycle) + 1
            if step <= sigCount then
                local sigName = tostring(sigList[step])
                setStatus("Авто-Play: нажимаю «Play»", "попытка " .. attemptIndex .. "/" .. maxAttempts .. " · firesignal(" .. sigName .. ")")
                autoTryFireSignal(play, sigName)
            else
                local ok, why = autoVimClick(play)
                if not ok then
                    S.autoLastAttemptAt = t
                    autoPrint("ошибка VIM: " .. tostring(why))
                end
                setStatus("Авто-Play: нажимаю «Play»", "попытка " .. attemptIndex .. "/" .. maxAttempts .. " · VirtualInputManager")
            end
            return
        end
        if not S.running then
            setStatus("YBA: главное меню", "нажмите Play вручную; авто-Play выключен")
        end
        return
    end

    -- LoadingScreen больше не активен: меню закрылось (нажатием Play или вручную).
    if S.autoMenuSince ~= nil then
        autoPrint(string.format("меню закрыто (Play сработал или нажат вручную) attempts=%d last=%s", S.autoMenuAttempts, tostring(S.autoLastMethod)))
        S.autoMenuSince = nil
        S.autoMenuAttempts = 0
        S.autoExhausted = false
        S.autoLastAttemptAt = -math.huge
        S.autoLaunching = true
    end
    S.autoLoadingLogged = false
    if not autoCfg.Enabled then return end
    if S.running then
        S.autoArmed = false
        S.autoStartReadySince = nil
        return
    end
    if not S.autoArmed then return end
    if type(API.fire) ~= "function" then
        S.autoArmed = false
        setStatus("Автозапуск недоступен: нет fireproximityprompt", "подбор не выполняется")
        return
    end
    local ready = world ~= nil and vector(world.position) and (tonumber(world.health) or 0) > 0
        and world.stateName ~= "Dead" and world.stateName ~= "Physics"
    if not ready then
        S.autoStartReadySince = nil
        setStatus("Автозапуск: жду загрузки мира", tostring(S.worldWhy or "персонаж ещё не готов"))
        return
    end
    if S.autoStartReadySince == nil then
        S.autoStartReadySince = t
        autoPrint("персонаж готов, автозапуск через " .. fmt(tonumber(autoCfg.Delay) or 1.0) .. " с")
    end
    local delay = math.max(0, tonumber(autoCfg.Delay) or 1.0)
    local elapsed = t - S.autoStartReadySince
    if elapsed < delay then
        setStatus("Автозапуск…", string.format("старт через %.1f с · персонаж готов", delay - elapsed))
        return
    end
    S.autoArmed = false
    S.autoStartReadySince = nil
    S.autoLaunching = false
    local ok, why = startWorker(true)
    if not ok then
        S.autoStartedByAuto = false
        autoPrint("автозапуск не удался: " .. tostring(why))
    end
end

-- ============================================================================
-- 12c. АВТОПОКУПКА LUCKY ARROW + СТАТИСТИКА АККАУНТА (v4.0)
-- Живая структура YBA v1.84 (MuMu, 27.12.2026):
--   HUD.Main.ToggleStore.MouseButton1Click -> ShopGui.Window.Visible=true
--   ShopGui.Window.Frame.Body.Grid.<card>.Card.Reward = "Lucky Arrow x1"
--   card.Action.MouseButton1Click -> Confirm.Visible=true (другой товар/цена = отмена)
--   Confirm.Yes.MouseButton1Click -> деньги уменьшаются на 75,000, Tool +1, карточка обновляется
--   ShopGui.Window.Frame.Close.MouseButton1Click -> магазин закрыт.
-- Покупка выполняется только при достаточно свежих и совпавших данных
-- инвентаря/баланса; цена проверяется и на карточке, и в окне подтверждения.
-- ============================================================================
do
    Buyer = {}
    local Account = {
        money = nil, lucky = 0, mysterious = 0, lastAt = -math.huge,
        lastMoney = nil, lastLucky = nil, lastChangeAt = 0,
    }
    Buyer.Account = Account

    local function cfg()
        return CONFIG.AutoBuyLucky or {}
    end
    Buyer.cfg = cfg

    local function formatInt(n)
        n = math.floor((tonumber(n) or 0) + 0.5)
        local sign = n < 0 and "-" or ""
        local s = tostring(math.abs(n))
        local out = ""
        while #s > 3 do
            out = " " .. s:sub(-3) .. out
            s = s:sub(1, -4)
        end
        return sign .. s .. out
    end
    Buyer.formatMoney = formatInt
    Buyer.formatInt = formatInt

    local function plainText(s)
        return (tostring(s or ""):gsub("<[^>]+>", ""))
    end

    local function digitsNumber(s)
        local d = tostring(s or ""):gsub("[^%d]", "")
        if d == "" then return nil end
        return tonumber(d)
    end

    -- Чтение статистики аккаунта: только клиентские деньги/инвентарь, без вызовов
    -- чужих remote. Троттлится, чтобы не нагружать кадры.
    function Buyer.refresh(force)
        local c = cfg()
        local t = now()
        local interval = math.max(0.1, tonumber(c.CheckInterval) or 0.4)
        if not force and t - Account.lastAt < interval then return Account end
        Account.lastAt = t
        local money = sellReadMoney()
        local lucky = sellCountTools(c.ItemName or "Lucky Arrow")
        local mysterious = sellCountTools("Mysterious Arrow")
        if money ~= Account.lastMoney or lucky ~= Account.lastLucky then Account.lastChangeAt = t end
        Account.money, Account.lastMoney = money, money
        Account.lucky, Account.lastLucky = lucky, lucky
        Account.mysterious = mysterious
        return Account
    end

    function Buyer.shouldBuy(money, arrows)
        local c = cfg()
        if c.Enabled ~= true then return false, "disabled" end
        arrows = math.floor(tonumber(arrows) or 0)
        local maxInv = math.max(1, math.floor(tonumber(c.MaxInventory) or 9))
        local trigger = math.max(0, math.min(math.floor(tonumber(c.TriggerInventory) or 0), maxInv - 1))
        local price = tonumber(c.Price) or 75000
        if arrows >= maxInv then return false, "full" end
        if arrows < trigger then return false, "need-arrows" end
        if type(money) ~= "number" then return false, "money-unknown" end
        if money < price then return false, "need-money" end
        return true, "ready"
    end

    -- Текст строки автопокупки в карточке «Аккаунт».
    function Buyer.statusText()
        local c = cfg()
        local A = Buyer.refresh(false)
        local t = now()
        if c.Enabled ~= true then return "Автопокупка выключена" end
        if S.buyInProgress then return "Покупаю Lucky Arrow…" end
        if S.buyNotice and t < (S.buyNoticeUntil or 0) then return tostring(S.buyNotice) end
        if S.buyCooldownUntil and t < S.buyCooldownUntil then
            return string.format("Покупка не удалась · повтор через %.0f с", math.max(1, math.ceil(S.buyCooldownUntil - t)))
        end
        local maxInv = math.max(1, math.floor(tonumber(c.MaxInventory) or 9))
        local trigger = math.max(0, math.min(math.floor(tonumber(c.TriggerInventory) or 0), maxInv - 1))
        local price = tonumber(c.Price) or 75000
        local goal = tonumber(c.GoalMoney) or 1000000
        local money = A.money
        if A.lucky >= maxInv then
            if money ~= nil and money >= goal then
                return string.format("Цель $%s достигнута · стрелы %d/%d", formatInt(goal), A.lucky, maxInv)
            end
            return string.format("%s %d/%d · копим до $%s", (C.luckyBought or 0) > 0 and "Куплено!" or "Собрано",
                A.lucky, maxInv, formatInt(goal))
        end
        if money == nil then return "Жду данные о балансе…" end
        if A.lucky < trigger then
            if money >= goal then
                return string.format("Цель $%s есть · жду стрелы %d/%d", formatInt(goal), A.lucky, trigger)
            elseif money >= price then
                return string.format("Копим стрелы: %d/%d · $%s уже есть", A.lucky, trigger, formatInt(money))
            end
            return string.format("Копим: стрелы %d/%d · деньги $%s/$%s", A.lucky, trigger, formatInt(money), formatInt(price))
        end
        if money < price then
            return string.format("%d/%d · до покупки не хватает $%s", A.lucky, maxInv, formatInt(price - money))
        end
        if not S.running then
            return string.format("%d/%d и $%s есть · покупка по «Старт»", A.lucky, maxInv, formatInt(price))
        end
        return string.format("%d/%d и $%s есть · покупаю Lucky Arrow", A.lucky, maxInv, formatInt(price))
    end

    -- Принудительно закрыть только тот магазин, который открыли мы сами.
    function Buyer.forceCloseShop(reason)
        if not S.buyOwnsShop then return end
        S.buyOwnsShop = false
        S.buyInProgress = false
        pcall(function()
            local fs = API.firesignal
            if type(fs) ~= "function" then return end
            local pg = autoPlayerGui()
            local shop = pg and pg:FindFirstChild("ShopGui")
            local win = shop and shop:FindFirstChild("Window")
            local frame = win and win:FindFirstChild("Frame")
            if not frame then return end
            local confirm = frame:FindFirstChild("Confirm")
            if confirm and safeGet(confirm, "Visible") == true then
                local no = confirm:FindFirstChild("No")
                if no then pcall(fs, safeGet(no, "MouseButton1Click")) end
            end
            if safeGet(win, "Visible") == true then
                local close = frame:FindFirstChild("Close")
                if close then pcall(fs, safeGet(close, "MouseButton1Click")) end
            end
            logLine("autobuy cleanup close (" .. tostring(reason or "") .. ")")
        end)
    end

    function Buyer._purchase(gen, world, serial)
        local c = cfg()
        local A = Buyer.refresh(true)
        local ready = Buyer.shouldBuy(A.money, A.lucky)
        if not ready then return false, "not-needed" end
        local price = tonumber(c.Price) or 75000
        local maxInv = math.max(1, math.floor(tonumber(c.MaxInventory) or 9))
        local itemName = tostring(c.ItemName or "Lucky Arrow")
        local itemLower = string.lower(itemName)
        local pg = autoPlayerGui()
        local shop = pg and pg:FindFirstChild("ShopGui")
        local win = shop and shop:FindFirstChild("Window")
        local frame = win and win:FindFirstChild("Frame")
        local hud = pg and pg:FindFirstChild("HUD")
        local mainHud = hud and hud:FindFirstChild("Main")
        local toggleStore = mainHud and mainHud:FindFirstChild("ToggleStore")
        if not (shop and win and frame and toggleStore) then return false, "ShopGui/ToggleStore не найдены" end
        if sellDialogueScreen and sellDialogueScreen() then return false, "busy-dialogue" end
        if safeGet(win, "Visible") == true then
            S.buyNotice = "Магазин открыт вручную — жду закрытия"
            S.buyNoticeUntil = now() + 2.0
            return false, "shop-open"
        end
        autoResolveApis()
        local fs = API.firesignal
        if type(fs) ~= "function" then return false, "firesignal недоступен в executor" end

        local function fire(obj, eventName)
            if not obj then return false, "объект не найден" end
            local sig = safeGet(obj, eventName or "MouseButton1Click")
            if sig == nil then return false, "нет сигнала " .. tostring(eventName) end
            local ok, err = pcall(fs, sig)
            return ok == true, tostring(err or "")
        end

        local function waitFor(pred, timeout)
            local untilT = now() + (tonumber(timeout) or 4.0)
            while true do
                if not aliveGen(gen) then return false, "stale" end
                local okP, val = pcall(pred)
                if okP and val then return true, val end
                if now() >= untilT then return false, "timeout" end
                task.wait(0.08)
            end
        end

        local cleaned = false
        local function cleanup()
            if cleaned then return end
            cleaned = true
            if not S.buyOwnsShop then return end
            pcall(function()
                local confirm = frame:FindFirstChild("Confirm")
                if confirm and safeGet(confirm, "Visible") == true then
                    local no = confirm:FindFirstChild("No")
                    if no then fire(no, "MouseButton1Click"); task.wait(0.12) end
                end
                if safeGet(win, "Visible") == true then
                    local close = frame:FindFirstChild("Close")
                    if close then fire(close, "MouseButton1Click"); task.wait(0.15) end
                end
            end)
            S.buyOwnsShop = false
        end

        S.buyOwnsShop = true
        S.buyNotice = nil
        autoPrint(string.format("LUCKY BUY: условия выполнены (деньги $%s, стрелы %d/%d, цена $%s) — открываю магазин",
            formatInt(A.money), A.lucky, maxInv, formatInt(price)))
        setStatus("Покупка Lucky Arrow…", string.format("баланс $%s · стрелы %d/%d · открываю магазин", formatInt(A.money), A.lucky, maxInv))
        local okOpen, openWhy = fire(toggleStore, "MouseButton1Click")
        if not okOpen then cleanup(); return false, "открытие магазина: " .. tostring(openWhy) end
        local okWin, winWhy = waitFor(function() return safeGet(win, "Visible") == true end, c.OpenTimeout)
        if not okWin then cleanup(); return false, "магазин не открылся: " .. tostring(winWhy) end
        autoPrint(string.format("LUCKY BUY: магазин открылся (деньги $%s, стрелы %d/%d), стабилизирую UI %.2f с",
            formatInt(A.money), A.lucky, maxInv, tonumber(c.ShopSettle) or 0.80))
        local settleUntil = now() + math.max(0, tonumber(c.ShopSettle) or 0.80)
        while now() < settleUntil do
            if not aliveGen(gen) then cleanup(); return false, "stale" end
            task.wait(0.05)
        end
        if not aliveGen(gen) then cleanup(); return false, "stale" end

        local body = frame:FindFirstChild("Body")
        local grid = body and body:FindFirstChild("Grid")
        if not grid then cleanup(); return false, "в магазине нет Body.Grid" end
        local card = nil
        for _, ch in ipairs(childrenOf(grid)) do
            if isA(ch, "GuiObject") and ch.Name ~= "CardTemplate" and safeGet(ch, "Visible") ~= false then
                local reward = ch:FindFirstChild("Reward", true)
                local rewardText = string.lower(tostring(safeGet(reward, "Text") or ""))
                if string.find(rewardText, itemLower, 1, true) then card = ch; break end
            end
        end
        if not card then cleanup(); return false, "карточка " .. itemName .. " не найдена в магазине" end
        local action = card:FindFirstChild("Action", true)
        if not action then cleanup(); return false, "у карточки нет кнопки Action" end
        local actionLabel = action:FindFirstChild("TextLabel", true)
        local shownPrice = digitsNumber(actionLabel and safeGet(actionLabel, "Text"))
        if shownPrice ~= price then
            cleanup()
            return false, string.format("цена на карточке $%s ≠ ожидаемой $%s — покупка отменена", tostring(shownPrice), formatInt(price))
        end
        autoPrint(string.format("LUCKY BUY: карточка %s найдена (Amount=%s, цена=$%s), нажимаю Action",
            tostring(card.Name), tostring(safeGet(card:FindFirstChild("Amount", true), "Text")), formatInt(shownPrice)))
        local okAction, whyAction = fire(action, "MouseButton1Click")
        if not okAction then cleanup(); return false, "клик Action: " .. tostring(whyAction) end
        local confirm = frame:FindFirstChild("Confirm")
        local okConfirm, whyConfirm = waitFor(function() return confirm and safeGet(confirm, "Visible") == true end, c.ConfirmTimeout)
        if not okConfirm then cleanup(); return false, "окно подтверждения не открылось: " .. tostring(whyConfirm) end
        autoPrint("LUCKY BUY: окно подтверждения открылось, проверяю товар и цену")
        local display = plainText(safeGet(confirm:FindFirstChild("Display"), "Text"))
        if not string.find(string.lower(display), itemLower, 1, true) then
            cleanup(); return false, "в подтверждении другой товар: " .. display
        end
        local confirmPrice = digitsNumber(plainText(safeGet(confirm:FindFirstChild("Price"), "Text")))
        if confirmPrice ~= price then
            cleanup()
            return false, string.format("цена в подтверждении %s ≠ %s — покупка отменена", tostring(confirmPrice), tostring(price))
        end
        if not aliveGen(gen) then cleanup(); return false, "stale" end
        -- Повторная проверка непосредственно перед списанием денег.
        A = Buyer.refresh(true)
        if not Buyer.shouldBuy(A.money, A.lucky) then cleanup(); return false, "условия изменились до подтверждения" end
        local moneyBefore, arrowsBefore = A.money, A.lucky
        local yes = confirm:FindFirstChild("Yes")
        if not yes then cleanup(); return false, "в подтверждении нет кнопки Yes" end
        setStatus("Покупка Lucky Arrow…", string.format("подтверждаю $%s · стрелы %d/%d", formatInt(price), arrowsBefore, maxInv))
        local okYes, whyYes = fire(yes, "MouseButton1Click")
        if not okYes then cleanup(); return false, "клик Yes: " .. tostring(whyYes) end

        -- После нажатия Yes платёж уже отправлен: доводим проверку результата до конца.
        local untilT = now() + (tonumber(c.ResultTimeout) or 4.0)
        local moneyAfter, arrowsAfter = nil, nil
        local verified = false
        while now() < untilT do
            task.wait(0.12)
            A = Buyer.refresh(true)
            moneyAfter, arrowsAfter = A.money, A.lucky
            if moneyAfter ~= nil and moneyAfter <= moneyBefore - price and arrowsAfter >= arrowsBefore + 1 then
                verified = true; break
            end
        end
        cleanup()
        if verified then
            local spent = moneyBefore - moneyAfter
            C.luckyBought = (C.luckyBought or 0) + 1
            C.luckySpent = (C.luckySpent or 0) + spent
            local goal = tonumber(c.GoalMoney) or 1000000
            if arrowsAfter < maxInv and moneyAfter >= price and Buyer.shouldBuy(moneyAfter, arrowsAfter) then
                S.buyNotice = string.format("Куплено! +1 Lucky Arrow · %d/%d · покупаю ещё", arrowsAfter, maxInv)
            else
                S.buyNotice = string.format("Куплено! +1 Lucky Arrow · %d/%d · копим до $%s", arrowsAfter, maxInv, formatInt(goal))
            end
            S.buyNoticeUntil = now() + 12.0
            S.buyCooldownUntil = nil
            S.lastBuyError = nil
            logLine(string.format("LUCKY BUY OK item=%s money=%d->%d spent=%d arrows=%d->%d goal=%d",
                itemName, moneyBefore, moneyAfter, spent, arrowsBefore, arrowsAfter, tonumber(c.GoalMoney) or 1000000))
            autoPrint(string.format("LUCKY BUY OK: $%s → $%s (списано $%s), стрелы %d → %d; дальше копим до $%s",
                formatInt(moneyBefore), formatInt(moneyAfter), formatInt(spent), arrowsBefore, arrowsAfter, formatInt(tonumber(c.GoalMoney) or 1000000)))
            if arrowsAfter < maxInv and moneyAfter >= price and Buyer.shouldBuy(moneyAfter, arrowsAfter) then
                setStatus(string.format("Куплен Lucky Arrow! Теперь %d/%d", arrowsAfter, maxInv),
                    string.format("−$%s · баланс $%s · покупаю следующую…", formatInt(spent), formatInt(moneyAfter)))
            else
                setStatus(string.format("Куплен Lucky Arrow! Теперь %d/%d", arrowsAfter, maxInv),
                    string.format("−$%s · баланс $%s · копим до $%s", formatInt(spent), formatInt(moneyAfter), formatInt(goal)))
            end
            return true, "ok"
        end
        return false, string.format("покупка не подтверждена: деньги $%s→$%s, стрелы %d→%d",
            formatInt(moneyBefore), moneyAfter ~= nil and formatInt(moneyAfter) or "?", arrowsBefore, arrowsAfter or arrowsBefore)
    end

    function Buyer.step(gen, world, serial)
        local c = cfg()
        local A = Buyer.refresh(false)
        local ready, why = Buyer.shouldBuy(A.money, A.lucky)
        if not ready then return false, why end
        local t = now()
        if S.buyCooldownUntil and t < S.buyCooldownUntil then return false, "cooldown" end
        if S.buyInProgress then return false, "busy" end
        autoResolveApis()
        if type(API.firesignal) ~= "function" then
            C.luckyBuyFailures = (C.luckyBuyFailures or 0) + 1
            S.lastBuyError = "firesignal недоступен в executor"
            S.buyCooldownUntil = t + math.max(30, (tonumber(c.RetryCooldown) or 20) * 3)
            autoPrint("автопокупка недоступна: firesignal=" .. type(API.firesignal) .. " (нужен Delta/executor с firesignal)")
            return false, "no-firesignal"
        end
        S.buyInProgress = true
        S.buyAttempts = (S.buyAttempts or 0) + 1
        local okCall, res, reason = xpcall(function() return Buyer._purchase(gen, world, serial) end, debug.traceback)
        if not okCall then
            Buyer.forceCloseShop("exception")
        end
        S.buyInProgress = false
        if not okCall then
            C.luckyBuyFailures = (C.luckyBuyFailures or 0) + 1
            S.lastBuyError = tostring(res)
            S.buyCooldownUntil = now() + (tonumber(c.RetryCooldown) or 20)
            logLine("autobuy exception: " .. tostring(res))
            autoPrint("ошибка автопокупки: " .. tostring(res))
            setStatus("Ошибка автопокупки — продолжаю фарм", tostring(res))
            return false, "error"
        end
        if res == true then return true, "ok" end
        reason = tostring(reason or "unknown")
        if reason == "stale" or reason == "shop-open" or reason == "busy-dialogue" or reason == "not-needed" then
            return false, reason
        end
        C.luckyBuyFailures = (C.luckyBuyFailures or 0) + 1
        S.lastBuyError = reason
        S.buyCooldownUntil = now() + (tonumber(c.RetryCooldown) or 20)
        logLine("autobuy FAIL: " .. reason)
        autoPrint("LUCKY BUY FAIL: " .. reason)
        setStatus("Lucky Arrow пока не куплен — продолжаю фарм", reason)
        return false, reason
    end

    -- Публичный запрос покупки для ручной проверки/диагностики (те же условия и подтверждения).
    function Buyer.TryNow()
        if not S.running or S.buyInProgress then return false, "busy-or-not-running" end
        return Buyer.step(S.generation, nil, S.charSerial)
    end
end

-- ============================================================================
-- 13. КОМПАКТНАЯ ПАНЕЛЬ. Не перехватывает геймплейный ввод и не закрывает меню игры.
-- ============================================================================
local function uiGeometry()
    local cam = Workspace.CurrentCamera
    local vs = cam and safeGet(cam, "ViewportSize") or nil
    local vw = vector(vs) and vs.X or 720
    local vh = vector(vs) and vs.Y or 1280
    if not finite(vw) or vw < 100 then vw = 720 end
    if not finite(vh) or vh < 100 then vh = 1280 end
    local wantW, wantH = CONFIG.UI.Width, CONFIG.UI.Height
    local scale = math.min(1, math.max(0.72, (vw - 16) / wantW))
    local w, h = math.floor(wantW * scale), math.floor(wantH * scale)
    local insetY = 0
    local ok, inset = pcall(function() return UserInputService:GetGuiInset() end)
    if ok and typeof(inset) == "Vector2" and finite(inset.Y) then insetY = math.max(0, inset.Y) end
    local x = clamp(CONFIG.UI.X, 6, math.max(6, vw - w - 6))
    local y = clamp(CONFIG.UI.Y, insetY + 6, math.max(insetY + 6, vh - h - 8))
    return math.floor(x), math.floor(y), w, h, scale
end

local function refreshUi(force)
    local t = now()
    if not force and t - S.lastUiAt < 0.15 then return end
    S.lastUiAt = t
    local ui = S.ui
    if not ui then return end
    pcall(function()
        local degradation = C.level * math.floor(CONFIG.AdaptiveGapFactor * 100)
        ui.confirmedValue.Text = tostring(C.confirmed or 0)
        ui.sentValue.Text = tostring(C.sent or 0)
        ui.unknownValue.Text = tostring(C.unknown or 0)
        ui.rateValue.Text = degradation > 0 and ("-" .. tostring(degradation) .. "%") or "0%"
        ui.unknownValue.TextColor3 = (C.unknown or 0) > 0 and ui.colors.warn or ui.colors.text
        ui.rateValue.TextColor3 = degradation > 0 and ui.colors.warn or ui.colors.good
        ui.meta.Text = string.format("Игнор %d  ·  Потери %d  ·  Попыток %d", C.ignored, C.visibilityLost, C.attempts)
        -- Аккаунт: деньги и стрелы читаются из клиентского HUD/инвентаря.
        local A = Buyer.refresh(false)
        local acctCfg = CONFIG.AutoBuyLucky or {}
        local goal = math.max(1, tonumber(acctCfg.GoalMoney) or 1000000)
        local maxLucky = math.max(1, tonumber(acctCfg.MaxInventory) or 9)
        local money = A.money
        if type(money) == "number" then
            ui.accountMoney.Text = Buyer.formatMoney(money) .. " $"
            ui.accountMoney.TextColor3 = money >= goal and ui.colors.good or ui.colors.text
            local ratio = math.max(0, math.min(1, money / goal))
            ui.accountProgressFill.Size = UDim2.new(ratio, 0, 1, 0)
            ui.accountPercent.Text = string.format("%d%% к цели", math.max(0, math.floor(money / goal * 100 + 0.5)))
            ui.accountPercent.TextColor3 = money >= goal and ui.colors.good or ui.colors.muted
        else
            ui.accountMoney.Text = "— $"
            ui.accountMoney.TextColor3 = ui.colors.muted
            ui.accountProgressFill.Size = UDim2.new(0, 0, 1, 0)
            ui.accountPercent.Text = "баланс ещё не виден"
            ui.accountPercent.TextColor3 = ui.colors.dim
        end
        ui.accountLucky.Text = string.format("%d / %d", A.lucky or 0, maxLucky)
        ui.accountMysterious.Text = string.format("%d / 25", A.mysterious or 0)
        ui.accountLucky.TextColor3 = (A.lucky or 0) >= maxLucky and ui.colors.warn or ui.colors.accentSoft
        ui.accountStatus.Text = Buyer.statusText()
        ui.accountStatus.TextColor3 = (S.buyInProgress or (S.buyNoticeUntil and now() < S.buyNoticeUntil)
            or (S.buyCooldownUntil and now() < S.buyCooldownUntil)) and ui.colors.accentSoft or ui.colors.muted
        ui.status.Text = tostring(S.shortStatus or "Готов")
        local detail = S.detailStatus
        if detail == nil or detail == "" then
            detail = string.format("автозапуск: %s  ·  авто-Play: %s",
                S.autoArmed and "включён" or "выключен", CONFIG.AutoPlay.Enabled and "включён" or "выключен")
        end
        ui.detail.Text = tostring(detail)
        if S.worldWhy then
            ui.hint.Text = "Мир не готов · " .. tostring(S.worldWhy)
        elseif type(API.fire) == "function" then
            local modeLabel = CONFIG.TravelMode == "Teleport" and "Телепорт" or "Пешком"
            ui.hint.Text = string.format("%s  ·  целей %d  ·  TP %d  ·  продано %d",
                modeLabel, S.eligibleCount or 0, C.teleportCount or 0, C.salesCompleted or 0)
        else
            ui.hint.Text = "fireproximityprompt недоступен · только скан и диагностика"
        end
    end)
end

local function createUi()
    local success, result = xpcall(function()
        local Color = Color3.fromRGB
        -- Тёмная тема «полночь + фиолетовый акцент»: глубокий графит, мягкие
        -- карточки, тонкие контуры, один яркий primary-акцент.
        local theme = {
            bg = Color(23, 20, 34),          -- #171422
            card = Color(34, 29, 52),        -- #221d34
            card2 = Color(42, 36, 64),       -- #2a2440
            stroke = Color(66, 55, 100),     -- #423764
            strokeSoft = Color(52, 44, 80),  -- #342c50
            accent = Color(139, 108, 255),   -- #8b6cff
            accentDeep = Color(119, 89, 241),-- #7759f1
            accentSoft = Color(190, 170, 255),
            text = Color(245, 242, 255),
            muted = Color(163, 154, 192),
            dim = Color(126, 117, 154),
            good = Color(126, 226, 176),
            warn = Color(247, 202, 120),
            danger = Color(255, 147, 164),
        }
        local screen = Instance.new("ScreenGui")
        screen.Name = "YbaItemScoutPanel"
        screen.ResetOnSpawn = false
        screen.IgnoreGuiInset = false
        screen.DisplayOrder = 30
        local parented = pcall(function() screen.Parent = CoreGui end)
        if not parented or screen.Parent ~= CoreGui then
            local pg = findClass(Players.LocalPlayer, "PlayerGui")
            if not pg then error("CoreGui и PlayerGui недоступны для панели") end
            screen.Parent = pg
        end
        local x, y, w, h, scale = uiGeometry()
        local function make(className, props, par)
            local o = Instance.new(className)
            if props then
                for k, v in pairs(props) do
                    local okP, errP = pcall(function() o[k] = v end)
                    if not okP then error(tostring(k) .. ": " .. tostring(errP)) end
                end
            end
            o.Parent = par
            return o
        end
        local font = Enum.Font.Gotham
        local bold = Enum.Font.GothamBold
        local medium = font
        local okMedium, medFont = pcall(function() return Enum.Font.GothamMedium end)
        if okMedium and medFont ~= nil then medium = medFont end
        local function round(obj, radius)
            local c = Instance.new("UICorner")
            c.CornerRadius = UDim.new(0, radius)
            c.Parent = obj
            return c
        end
        local function outline(obj, color, thickness, transparency)
            local s = Instance.new("UIStroke")
            s.Color = color
            s.Thickness = thickness or 1
            s.Transparency = transparency or 0
            s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
            s.Parent = obj
            return s
        end
        -- Мягкая тень под панелью.
        local shadow = make("Frame", {
            Name = "Shadow", BackgroundColor3 = Color(4, 3, 9), BackgroundTransparency = 0.38,
            BorderSizePixel = 0, Size = UDim2.new(0, w + 8, 0, h + 8),
            Position = UDim2.new(0, x - 4, 0, y + 5), ZIndex = 1,
        }, screen)
        round(shadow, 18)
        local panel = make("Frame", {
            Name = "Panel", BackgroundColor3 = theme.bg, BackgroundTransparency = 0,
            BorderSizePixel = 0, Size = UDim2.new(0, w, 0, h), Position = UDim2.new(0, x, 0, y),
            ClipsDescendants = true, ZIndex = 2,
        }, screen)
        round(panel, 16)
        outline(panel, theme.strokeSoft, 1, 0.05)
        -- Шапка: фиолетовый знак, название, подпись, бейдж версии.
        local mark = make("Frame", {
            Name = "Mark", BackgroundColor3 = theme.accentDeep, BorderSizePixel = 0,
            Size = UDim2.new(0, 27, 0, 27), Position = UDim2.new(0, 12, 0, 9), ZIndex = 3,
        }, panel)
        round(mark, 8)
        outline(mark, theme.accent, 1, 0.25)
        make("TextLabel", {
            Name = "MarkGlyph", BackgroundTransparency = 1, Text = "Y", TextColor3 = theme.text,
            Font = bold, TextSize = 16, TextXAlignment = Enum.TextXAlignment.Center,
            TextYAlignment = Enum.TextYAlignment.Center, Size = UDim2.new(1, 0, 1, 0), ZIndex = 4,
        }, mark)
        make("TextLabel", {
            Name = "Title", BackgroundTransparency = 1, Text = "YBA Item Scout",
            TextColor3 = theme.text, Font = bold, TextSize = math.max(12, math.floor(16 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(1, -95, 0, 18), Position = UDim2.new(0, 48, 0, 7), ZIndex = 3,
        }, panel)
        make("TextLabel", {
            Name = "Subtitle", BackgroundTransparency = 1, Text = "Delta · MuMu · автопилот",
            TextColor3 = theme.muted, Font = font, TextSize = math.max(8, math.floor(10 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, Size = UDim2.new(1, -95, 0, 12),
            Position = UDim2.new(0, 48, 0, 24), ZIndex = 3,
        }, panel)
        local versionPill = make("Frame", {
            Name = "VersionPill", BackgroundColor3 = theme.card2, BorderSizePixel = 0,
            Size = UDim2.new(0, 48, 0, 19), Position = UDim2.new(1, -60, 0, 13), ZIndex = 3,
        }, panel)
        round(versionPill, 9)
        outline(versionPill, theme.stroke, 1, 0.25)
        make("TextLabel", {
            Name = "Version", BackgroundTransparency = 1, Text = "v4.6", TextColor3 = theme.accentSoft,
            Font = medium, TextSize = math.max(8, math.floor(10 * scale)),
            TextXAlignment = Enum.TextXAlignment.Center, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(1, 0, 1, 0), ZIndex = 4,
        }, versionPill)
        -- Статусная карточка с акцентной полосой.
        local statusCard = make("Frame", {
            Name = "StatusCard", BackgroundColor3 = theme.card, BorderSizePixel = 0,
            Size = UDim2.new(1, -24, 0, 48), Position = UDim2.new(0, 12, 0, 40), ClipsDescendants = true, ZIndex = 3,
        }, panel)
        round(statusCard, 11)
        outline(statusCard, theme.stroke, 1, 0.3)
        local statusBar = make("Frame", {
            Name = "StatusAccent", BackgroundColor3 = theme.accent, BorderSizePixel = 0,
            Size = UDim2.new(0, 3, 0, 26), Position = UDim2.new(0, 8, 0, 11), ZIndex = 4,
        }, statusCard)
        round(statusBar, 2)
        local status = make("TextLabel", {
            Name = "Status", BackgroundTransparency = 1, Text = "Запуск…", TextColor3 = theme.text,
            Font = medium, TextSize = math.max(11, math.floor(14 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            TextTruncate = Enum.TextTruncate.AtEnd, Size = UDim2.new(1, -34, 0, 21),
            Position = UDim2.new(0, 19, 0, 5), ZIndex = 4,
        }, statusCard)
        local detail = make("TextLabel", {
            Name = "Detail", BackgroundTransparency = 1, Text = "", TextColor3 = theme.muted,
            Font = font, TextSize = math.max(8, math.floor(10 * scale)), TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Center, TextTruncate = Enum.TextTruncate.AtEnd,
            Size = UDim2.new(1, -34, 0, 14), Position = UDim2.new(0, 19, 0, 27), ZIndex = 4,
        }, statusCard)
        -- Четыре плитки статистики.
        local tileW, tileGap, tileY, tileH = 78, 6, 94, 44
        local function statTile(index, caption, value, valueColor)
            local tile = make("Frame", {
                Name = "Stat" .. index, BackgroundColor3 = theme.card, BorderSizePixel = 0,
                Size = UDim2.new(0, tileW, 0, tileH),
                Position = UDim2.new(0, 12 + (index - 1) * (tileW + tileGap), 0, tileY), ZIndex = 3,
            }, panel)
            round(tile, 10)
            outline(tile, theme.stroke, 1, 0.35)
            local valueLabel = make("TextLabel", {
                Name = "Value", BackgroundTransparency = 1, Text = value, TextColor3 = valueColor,
                Font = bold, TextSize = math.max(13, math.floor(18 * scale)), TextScaled = false,
                TextXAlignment = Enum.TextXAlignment.Center, TextYAlignment = Enum.TextYAlignment.Center,
                Size = UDim2.new(1, 0, 0, 21), Position = UDim2.new(0, 0, 0, 4), ZIndex = 4,
            }, tile)
            make("TextLabel", {
                Name = "Caption", BackgroundTransparency = 1, Text = caption, TextColor3 = theme.muted,
                Font = font, TextSize = math.max(8, math.floor(9.5 * scale)),
                TextXAlignment = Enum.TextXAlignment.Center, TextYAlignment = Enum.TextYAlignment.Center,
                Size = UDim2.new(1, 0, 0, 13), Position = UDim2.new(0, 0, 0, 25), ZIndex = 4,
            }, tile)
            return valueLabel
        end
        local confirmedValue = statTile(1, "Подтв.", "0", theme.good)
        local sentValue = statTile(2, "Заявки", "0", theme.accentSoft)
        local unknownValue = statTile(3, "Неизвестно", "0", theme.text)
        local rateValue = statTile(4, "Темп", "0%", theme.good)
        local meta = make("TextLabel", {
            Name = "Meta", BackgroundTransparency = 1, Text = "Игнор 0  ·  Потери 0  ·  Попыток 0",
            TextColor3 = theme.muted, Font = font, TextSize = math.max(8, math.floor(10.5 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            TextTruncate = Enum.TextTruncate.AtEnd, Size = UDim2.new(1, -24, 0, 13),
            Position = UDim2.new(0, 12, 0, 143), ZIndex = 3,
        }, panel)
        local hint = make("TextLabel", {
            Name = "Hint", BackgroundTransparency = 1, Text = "",
            TextColor3 = theme.dim, Font = font, TextSize = math.max(8, math.floor(10 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            TextTruncate = Enum.TextTruncate.AtEnd, Size = UDim2.new(1, -24, 0, 13),
            Position = UDim2.new(0, 12, 0, 156), ZIndex = 3,
        }, panel)
        -- Карточка «Аккаунт»: реальные деньги и стрелы из HUD/инвентаря + автопокупка.
        local accountCard = make("Frame", {
            Name = "AccountCard", BackgroundColor3 = theme.card, BorderSizePixel = 0,
            Size = UDim2.new(1, -24, 0, 108), Position = UDim2.new(0, 12, 0, 174),
            ClipsDescendants = true, ZIndex = 3,
        }, panel)
        round(accountCard, 12)
        outline(accountCard, theme.stroke, 1, 0.15)
        make("TextLabel", {
            Name = "AccountTitle", BackgroundTransparency = 1, Text = "АККАУНТ",
            TextColor3 = theme.accentSoft, Font = bold, TextSize = math.max(7, math.floor(9.5 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(0, 120, 0, 12), Position = UDim2.new(0, 12, 0, 8), ZIndex = 4,
        }, accountCard)
        local accountGoal = make("TextLabel", {
            Name = "AccountGoal", BackgroundTransparency = 1,
            Text = "ЦЕЛЬ  $" .. Buyer.formatInt(tonumber(CONFIG.AutoBuyLucky.GoalMoney) or 1000000),
            TextColor3 = theme.muted, Font = medium, TextSize = math.max(7, math.floor(9 * scale)),
            TextXAlignment = Enum.TextXAlignment.Right, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(0, 200, 0, 12), Position = UDim2.new(1, -210, 0, 8), ZIndex = 4,
        }, accountCard)
        local accountMoney = make("TextLabel", {
            Name = "AccountMoney", BackgroundTransparency = 1, Text = "— $",
            TextColor3 = theme.text, Font = bold, TextSize = math.max(14, math.floor(20 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            TextTruncate = Enum.TextTruncate.AtEnd, Size = UDim2.new(0, 205, 0, 27),
            Position = UDim2.new(0, 12, 0, 20), ZIndex = 4,
        }, accountCard)
        local accountPercent = make("TextLabel", {
            Name = "AccountPercent", BackgroundTransparency = 1, Text = "—",
            TextColor3 = theme.muted, Font = medium, TextSize = math.max(8, math.floor(10 * scale)),
            TextXAlignment = Enum.TextXAlignment.Right, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(0, 132, 0, 18), Position = UDim2.new(1, -144, 0, 25), ZIndex = 4,
        }, accountCard)
        local accountTrack = make("Frame", {
            Name = "AccountProgressTrack", BackgroundColor3 = theme.bg, BorderSizePixel = 0,
            Size = UDim2.new(0, 308, 0, 4), Position = UDim2.new(0, 12, 0, 51), ZIndex = 4,
        }, accountCard)
        round(accountTrack, 2)
        local accountProgressFill = make("Frame", {
            Name = "AccountProgressFill", BackgroundColor3 = theme.accent, BorderSizePixel = 0,
            Size = UDim2.new(0, 0, 1, 0), Position = UDim2.new(0, 0, 0, 0), ZIndex = 5,
        }, accountTrack)
        round(accountProgressFill, 2)
        make("TextLabel", {
            Name = "LuckyCaption", BackgroundTransparency = 1, Text = "LUCKY ARROWS",
            TextColor3 = theme.muted, Font = medium, TextSize = math.max(7, math.floor(9 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(0, 150, 0, 11), Position = UDim2.new(0, 12, 0, 61), ZIndex = 4,
        }, accountCard)
        local accountLucky = make("TextLabel", {
            Name = "AccountLucky", BackgroundTransparency = 1, Text = "0 / 10",
            TextColor3 = theme.accentSoft, Font = bold, TextSize = math.max(11, math.floor(15 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(0, 150, 0, 19), Position = UDim2.new(0, 12, 0, 72), ZIndex = 4,
        }, accountCard)
        local accountDivider = make("Frame", {
            Name = "AccountDivider", BackgroundColor3 = theme.strokeSoft, BackgroundTransparency = 0.25,
            BorderSizePixel = 0, Size = UDim2.new(0, 1, 0, 29), Position = UDim2.new(0, 164, 0, 61), ZIndex = 4,
        }, accountCard)
        make("TextLabel", {
            Name = "MysteriousCaption", BackgroundTransparency = 1, Text = "MYSTERIOUS ARROWS",
            TextColor3 = theme.muted, Font = medium, TextSize = math.max(7, math.floor(9 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(0, 155, 0, 11), Position = UDim2.new(0, 172, 0, 61), ZIndex = 4,
        }, accountCard)
        local accountMysterious = make("TextLabel", {
            Name = "AccountMysterious", BackgroundTransparency = 1, Text = "0 / 25",
            TextColor3 = theme.text, Font = bold, TextSize = math.max(11, math.floor(15 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.new(0, 150, 0, 19), Position = UDim2.new(0, 172, 0, 72), ZIndex = 4,
        }, accountCard)
        local accountStatus = make("TextLabel", {
            Name = "AccountStatus", BackgroundTransparency = 1, Text = "Жду данные о балансе…",
            TextColor3 = theme.muted, Font = font, TextSize = math.max(7, math.floor(9.5 * scale)),
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center,
            TextTruncate = Enum.TextTruncate.AtEnd, Size = UDim2.new(1, -24, 0, 13),
            Position = UDim2.new(0, 12, 0, 93), ZIndex = 4,
        }, accountCard)
        local function button(name, text, bx, by, bw, bh, bg, fg, radius, sizePx, fontObj, strokeColor, strokeAlpha)
            local b = make("TextButton", {
                Name = name, Text = text, TextColor3 = fg, Font = fontObj or bold,
                TextSize = math.max(10, math.floor((sizePx or 13) * scale)), BackgroundColor3 = bg,
                BorderSizePixel = 0, AutoButtonColor = true, TextScaled = false, TextWrapped = false,
                Size = UDim2.new(0, bw, 0, bh), Position = UDim2.new(0, bx, 0, by), ZIndex = 4,
            }, panel)
            round(b, radius or 10)
            if strokeColor then outline(b, strokeColor, 1, strokeAlpha or 0) end
            return b
        end
        local startBtn = button("Start", "Старт", 12, 294, 120, 36, theme.accentDeep, theme.text, 11, 15, bold, theme.accent, 0.2)
        local pauseBtn = button("Pause", "Пауза", 138, 294, 98, 36, theme.card2, Color(236, 230, 252), 11, 13, medium, theme.stroke, 0)
        local stopBtn = button("Stop", "Стоп", 242, 294, 102, 36, Color(63, 35, 52), theme.danger, 11, 13, medium, Color(108, 59, 80), 0)
        local repeatBtn = button("Repeat", "Повтор вручную", 12, 336, 176, 26, theme.card, theme.accentSoft, 8, 11.5, medium, theme.stroke, 0.1)
        local diagBtn = button("Diagnose", "Диагностика", 194, 336, 150, 26, theme.card, theme.accentSoft, 8, 11.5, medium, theme.stroke, 0.1)
        S.ui = {
            screen = screen, frame = panel, colors = theme, status = status, detail = detail,
            confirmedValue = confirmedValue, sentValue = sentValue, unknownValue = unknownValue, rateValue = rateValue,
            meta = meta, hint = hint, start = startBtn, pause = pauseBtn, stop = stopBtn,
            repeatBtn = repeatBtn, diag = diagBtn,
            accountCard = accountCard, accountMoney = accountMoney, accountPercent = accountPercent,
            accountProgressFill = accountProgressFill, accountLucky = accountLucky,
            accountMysterious = accountMysterious, accountStatus = accountStatus,
        }
        return true
    end, debug.traceback)
    if not success then
        logLine("UI unavailable: " .. tostring(result))
        print("[YBA-SCOUT] Панель не создана: " .. tostring(result) .. ". Логика продолжает работать через API.")
        S.ui = nil
        return false
    end
    return true
end

-- ============================================================================
-- 14. ДИАГНОСТИКА / ПЕРЕСКАН / ЖУРНАЛ
-- ============================================================================
local function recountEligible()
    local n = 0
    for _, rec in pairs(S.seen) do
        if rec.eligible and rec.present then n += 1 end
    end
    S.eligibleCount = n
    return n
end

local function runDiagnose()
    if S.destroyed then return "" end
    local world = readWorld()
    processEventQueue()
    if world then spatialRefresh(world, true) end
    local text = diagnosticLog()
    recountEligible()
    local total, elig = 0, 0
    for _, rec in pairs(S.seen) do total += 1; if rec.eligible and rec.present then elig += 1 end end
    setStatus(string.format("Диагностика: записей %d, подходят %d", total, elig),
        type(API.fire) == "function" and "подробности в консоли; подбор по Старт" or "fireproximityprompt отсутствует — подбор не выполняется")
    logLine(string.format("DIAG tracked=%d eligible=%d api=%s", total, elig, tostring(API.fire ~= nil)))
    refreshUi(true)
    return text
end

local function rescan()
    if S.destroyed then return end
    S.seen = {}
    S.indexStack = {}
    S.indexVisited = 0; S.indexTruncated = false; S.indexDone = false
    S.spatialAt = -math.huge
    S.validateCursor = 1
    S.eventQueue = {}
    S.target = nil; S.manualFor = nil
    destroyRoute()
    logLine("RESCAN")
    local world = readWorld()
    if world then spatialRefresh(world, true) end
    setStatus(S.running and "Пересканирую Workspace…" or "Готов. Скан идёт; нажмите Старт")
    refreshUi(true)
end

function saveLog()
    if not CONFIG.WriteLog or type(API.writefile) ~= "function" then return false end
    local ok = pcall(function()
        local lines = {
            "=== YBA Item Scout 4.6 — журнал последнего запуска ===",
            "confirmed считается ТОЛЬКО по проверенной функции CONFIG.Feedback.",
            "Исчезновение модели после fireproximityprompt — unknown, не собранный предмет.",
            string.format("confirmed=%d sent=%d attempts=%d ignored=%d unknown=%d lostVisibility=%d errors=%d",
                C.confirmed, C.sent, C.attempts, C.ignored, C.unknown, C.visibilityLost, C.errors),
            string.format("adaptiveLevel=%d effectiveGap=%.2fs window=%d/%ds",
                C.level, Rate.gap(), Rate.effectiveCount(), CONFIG.WindowSeconds),
            string.format("salesCompleted=%d itemsSold=%d moneyGained=%d salesFailed=%d",
                C.salesCompleted or 0, C.itemsSold or 0, C.moneyGained or 0, C.salesFailed or 0),
            "--- последние события ---",
        }
        for _, line in ipairs(S.logs) do lines[#lines + 1] = line end
        API.writefile(CONFIG.LogFile, table.concat(lines, "\n"))
    end)
    return ok
end

-- ============================================================================
-- 15. СОБЫТИЯ МИРА И ПЕРСОНАЖА
-- ============================================================================
local function connect(signal, fn)
    if signal == nil then return end
    local ok, conn = pcall(function() return signal:Connect(fn) end)
    if ok and conn ~= nil then S.connections[#S.connections + 1] = conn end
end

local function onCharacterChanged(reason)
    S.charSerial += 1
    stopTeleportHold("respawn/character changed")
    stopDrive(); destroyRoute()
    abandonInFlight("respawn")
    S.target = nil; S.manualFor = nil; S.plan = nil; S.nextPickupAt = nil
    S.boundChar = nil; S.boundAt = 0
    logLine("character event=" .. tostring(reason) .. " serial=" .. tostring(S.charSerial) .. " stale actions canceled")
    if S.running then
        setStatus("Персонаж сменился/респавн — жду загрузки", "старые цель и маршрут сброшены")
    end
end

local function tickHeartbeat(dt)
    if S.destroyed then return end
    local ok, err = xpcall(function()
        local world, why = readWorld()
        if world then S.worldWhy = nil else S.worldWhy = tostring(why or "неизвестно") end
        autoController(world)
        maintenance(world)
        recountEligible()
        if Buyer then Buyer.refresh(false) end
        refreshUi(false)
    end, debug.traceback)
    if not ok then
        S.scanErrorCount = (S.scanErrorCount or 0) + 1
        if S.scanErrorCount <= 3 then logLine("heartbeat: " .. tostring(err)) end
    end
end

local function characterOfPlayer(pl)
    return pl and safeGet(pl, "Character") or nil
end

do
    local pl = Players.LocalPlayer
    if pl then
        local sigAdd, sigRem = Workspace.DescendantAdded, Workspace.DescendantRemoving
        connect(sigAdd, function(obj)
            if S.destroyed then return end
            if classOf(obj) == "ProximityPrompt" then queueInspect(obj, "added") end
        end)
        connect(sigRem, function(obj)
            if S.destroyed then return end
            local rec = S.seen[obj]
            if rec then
                local okAlive = pcall(function()
                    return obj == rec.instance and obj.Parent == rec.host and rec.host ~= nil
                        and rec.host:IsDescendantOf(Workspace) and rec.root ~= nil and rec.root:IsDescendantOf(Workspace)
                end)
                if not okAlive then
                    rec.present = false; rec.eligible = false
                    rec.reason = "Instance удалён из Workspace (возможно, стриминг или подбор)"
                    rec.lastChecked = now()
                end
            end
        end)
        connect(safeGet(ProximityPromptService, "PromptTriggered"), function(prompt, inputType)
            if S.destroyed then return end
            local a = S.inFlight
            if a and prompt == a.instance then
                a.triggered = true
                C.triggeredSignals += 1
                logLine("PromptTriggered (client signal; NOT server confirmation) item=" .. tostring(a.name))
            end
        end)
        connect(safeGet(pl, "CharacterRemoving"), function(ch)
            onCharacterChanged("Removing:" .. tostring(ch))
        end)
        connect(safeGet(pl, "CharacterAdded"), function(ch)
            onCharacterChanged("Added:" .. tostring(ch))
        end)
        if type(Workspace.GetPropertyChangedSignal) == "function" then
            local okPM = pcall(function()
                local sig = Workspace:GetPropertyChangedSignal("CurrentCamera")
                if sig then connect(sig, function()
                    if S.running and S.boundChar then
                        -- Смена камеры/переход в меню — не подбираем и не двигаемся.
                        stopTeleportHold("camera changed")
                        stopDrive(); S.nextPickupAt = now() + 0.8
                    end
                end) end
            end)
            if not okPM then end
        end
        connect(RunService.Heartbeat, tickHeartbeat)
    end
end

-- ============================================================================
-- 16. ПУБЛИЧНЫЙ API И ЗАВЕРШЕНИЕ РАБОТЫ
-- ============================================================================
local Exported = {}

local function destroy()
    if S.destroyed then return end
    stopWorker()
    S.destroyed = true
    for _, conn in ipairs(S.connections) do pcall(function() conn:Disconnect() end) end
    S.connections = {}
    saveLog()
    pcall(function() if S.ui and S.ui.screen then S.ui.screen:Destroy() end end)
    S.ui = nil
    if ENV then
        if ENV.YbaItemScout == Exported then ENV.YbaItemScout = nil end
        if ENV.YbaItemScoutDestroy == destroy then ENV.YbaItemScoutDestroy = nil end
    end
    print(string.format("[YBA-SCOUT] stopped | confirmed=%d sent=%d ignored=%d unknown=%d",
        C.confirmed, C.sent, C.ignored, C.unknown))
end

Exported.Start = startWorker
Exported.Pause = pauseWorker
Exported.Stop = stopWorker
Exported.RepeatPickup = requestRepeat
Exported.TryBuyLucky = function() return Buyer.TryNow() end
Exported.Diagnose = runDiagnose
Exported.Rescan = rescan
Exported.Destroy = destroy
Exported.SaveLog = saveLog
Exported.GetState = function()
    local world = readWorld()
    local account = Buyer and Buyer.refresh(false) or nil
    return {
        running = S.running, paused = S.paused == true, generation = S.generation,
        status = S.shortStatus, detail = S.detailStatus,
        counts = {
            confirmed = C.confirmed, sent = C.sent, attempts = C.attempts,
            ignored = C.ignored, unknown = C.unknown, lostVisibility = C.visibilityLost,
            skipped = C.skipped, errors = C.errors, triggeredSignals = C.triggeredSignals,
            withinWindow = Rate.withinWindow(now()), adaptiveLevel = C.level,
            effectiveGap = Rate.gap(), effectiveWindowCount = Rate.effectiveCount(),
            patrolVisited = C.patrolVisited or 0, patrolFailed = C.patrolFailed or 0,
            teleportCount = C.teleportCount or 0, travelMode = CONFIG.TravelMode,
            badSpotsMarked = C.badSpotsMarked or 0, routeRejected = C.routeRejected or 0,
            teleportMisses = C.teleportMisses or 0, routesAvoided = C.routesAvoided or 0,
            salesCompleted = C.salesCompleted or 0, itemsSold = C.itemsSold or 0, moneyGained = C.moneyGained or 0,
            salesFailed = C.salesFailed or 0,
            inventoryConfirmed = C.inventoryConfirmed or 0, inventoryFeedback = CONFIG.InventoryFeedback == true,
            rateConfirmStep = CONFIG.RateConfirmStep or 1,
            autoArmed = S.autoArmed, autoStartedByAuto = S.autoStartedByAuto == true,
            autoMenuActive = S.autoMenuActive == true, autoMenuAttempts = S.autoMenuAttempts or 0,
            autoAttemptsTotal = S.autoAttemptsTotal or 0,
            autoExhausted = S.autoExhausted == true, autoLastMethod = S.autoLastMethod,
            luckyBought = C.luckyBought or 0, luckySpent = C.luckySpent or 0,
            luckyBuyFailures = C.luckyBuyFailures or 0,
        },
        account = {
            money = account and account.money or nil, luckyArrows = account and account.lucky or 0,
            mysteriousArrows = account and account.mysterious or 0,
            goalMoney = tonumber(CONFIG.AutoBuyLucky.GoalMoney) or 1000000,
            luckyMax = tonumber(CONFIG.AutoBuyLucky.MaxInventory) or 9,
        },
        autoBuyLucky = {
            enabled = CONFIG.AutoBuyLucky.Enabled == true, price = tonumber(CONFIG.AutoBuyLucky.Price) or 75000,
            triggerInventory = tonumber(CONFIG.AutoBuyLucky.TriggerInventory) or 0,
            maxInventory = tonumber(CONFIG.AutoBuyLucky.MaxInventory) or 9,
            goalMoney = tonumber(CONFIG.AutoBuyLucky.GoalMoney) or 1000000,
            inProgress = S.buyInProgress == true, lastError = S.lastBuyError,
            statusText = Buyer and Buyer.statusText() or nil,
        },
        routing = Routing.stats(now()),
        apiAvailable = type(API.fire) == "function",
        targets = describeTargets(world),
        logs = S.logs,
    }
end
Exported._debug = { S = S, C = C, Rate = Rate, MoveBudget = MoveBudget, API = API, Config = CONFIG, pathMatches = pathMatches, Buyer = Buyer, Routing = Routing }

if ENV then
    ENV.YbaItemScout = Exported
    ENV.YbaItemScoutDestroy = destroy
end

createUi()
if S.ui then
    connect(S.ui.start.Activated, function()
        if not S.destroyed then startWorker() end
    end)
    connect(S.ui.pause.Activated, function()
        if not S.destroyed then pauseWorker() end
    end)
    connect(S.ui.stop.Activated, function()
        if not S.destroyed then stopWorker() end
    end)
    connect(S.ui.repeatBtn.Activated, function()
        if not S.destroyed then requestRepeat() end
    end)
    connect(S.ui.diag.Activated, function()
        if not S.destroyed then pcall(runDiagnose) end
    end)
    local x, y = uiGeometry()
    pcall(function()
        S.ui.frame.Position = UDim2.new(0, x, 0, y)
    end)
end

S.started = true
if type(API.fire) == "function" then
    setStatus("Готов. Идёт фоновая проверка; нажмите Старт")
else
    setStatus("Нет fireproximityprompt: доступен только скан", "подбор не выполняется; собранных предметов нет")
end
refreshUi(true)
print(string.format("[YBA-SCOUT v4.6] ready | travel=%s | sell=%s | pickupFeedback=%s | autoStart=%s | autoPlay=%s | autoSkip=%s | autoBuyLucky=%s | fireproximityprompt=%s | writefile=%s | UI=%s",
    tostring(CONFIG.TravelMode),
    tostring(CONFIG.Sell.Enabled),
    CONFIG.InventoryFeedback and "inventory" or (type(CONFIG.Feedback) == "function" and "custom" or "none"),
    tostring(CONFIG.AutoStart.Enabled), tostring(CONFIG.AutoPlay.Enabled), tostring(CONFIG.AutoSkip.Enabled),
    tostring(CONFIG.AutoBuyLucky.Enabled),
    tostring(API.fire ~= nil), tostring(API.writefile ~= nil), tostring(S.ui ~= nil)))
-- Конец файла. Внешние зависимости и loadstring не используются.
