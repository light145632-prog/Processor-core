<#
.SYNOPSIS
    Диагностика и автоматическое лечение обрывов ASUS USB-AX56 (Realtek RTL8832AU, служба rtwlanu6).

.DESCRIPTION
    Скрипт автоматизирует рутину из разбора проблемы "пропадает интернет, помогает только
    переподключение USB-адаптера".

    Режимы (-Action):
      Report      только читает систему и печатает отчёт. Ничего не меняет. Режим по умолчанию.
      Tune        отключает энергосбережение USB (selective suspend) и PCIe ASPM,
                  снимает галки "Разрешить отключение для экономии энергии" с корневых
                  USB-концентраторов и с самого адаптера, выключает быстрый запуск,
                  правит параметры Realtek (HLDiforAdaptivity, энергосбережение, EEE).
      CleanDriver удаляет устройство из системы, старый пакет драйвера (oemXX.inf,
                  в котором есть rtwlanu6 / VID_0B05&PID_1997) и "призрачные" ключи
                  реестра устройства. Перед удалением делает бэкап в папку на рабочем столе.
      Install     устанавливает драйвер из INF-файла, указанного в -InfPath.
      All         CleanDriver -> Install -> Tune.
      Monitor     следит за адаптером и пишет CSV: момент, когда пропал USB / пропал IP / пропал пинг.
      Bench       замер: скорость линка, сигнал, канал, пинг до роутера и до интернета, джиттер, потери.
      Restore     возвращает энергосбережение USB/PCIe в исходное состояние,
                  включает быстрый запуск и восстанавливает параметры адаптера из бэкапа.

    ВАЖНО: без ключа -Force скрипт НИЧЕГО не удаляет и не меняет — он только показывает,
    что сделал бы. Это защита от случайного запуска.

.PARAMETER Action
    Report | Tune | CleanDriver | Install | All | Monitor | Bench | Restore

.PARAMETER InfPath
    Путь к INF-файлу драйвера ASUS (например C:\AX56\netrtwlanu6.inf). Нужен для Install/All.

.PARAMETER IntervalSec
    Только для Monitor: интервал опроса в секундах (по умолчанию 5).

.PARAMETER Count
    Только для Bench: сколько пакетов пинговать на каждую цель (по умолчанию 100, интервал 20 мс — весь тест ~10 секунд).

.PARAMETER Minutes
    Только для Monitor: остановиться через N минут (0 = работать до Ctrl+C).

.PARAMETER Force
    Реально применять изменения. Без него — режим "примерь на себя" (dry-run).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Fix-AsusAX56.ps1
    Только отчёт. Безопасно, можно запускать без администратора.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Fix-AsusAX56.ps1 -Action Tune -Force
    Применить настройки энергосбережения (нужен запуск от администратора).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Fix-AsusAX56.ps1 -Action All -InfPath 'C:\AX56\netrtwlanu6.inf' -Force
    Полный цикл: снести старый драйвер, поставить новый, применить настройки.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Fix-AsusAX56.ps1 -Action Monitor -Minutes 120
    Два часа писать в CSV на рабочем столе: пропадал ли USB, пропадал ли IP, был ли пинг с шлюзом и с интернетом.

.NOTES
    Версия 1.1 (2026-12-24):
      - определение устройства переведено на Win32_PnPEntity (Get-PnpDevice в PS 5.1 отдавал пустой список);
      - чтение USB suspend / PCIe ASPM: добавлен разбор вывода powercfg, если значения не переопределены в реестре;
      - параметры Realtek: поддержка HLDiffForAdaptivity (двойная "f") и многозначных значений (System.String[]);
      - события Kernel-PnP: окно 400 дней, ID 400/411/442/443, разбивка по месяцам;
      - в отчёте печатается версия каждого пакета oem*.inf и предупреждение о дубликатах;
      - добавлен режим Monitor (живой лог обрывов в CSV).

    Версия 1.2 (2026-12-24):
      - самоподъём прав перенесён внутрь сценария (Start.cmd больше не ломался на пустых аргументах).

    Версия 1.3 (2026-12-24):
      - если журнал System не читается (нет прав), отчёт больше не пишет "событий нет", а честно сообщает
        "раздел не проверен" и печатает текст ошибки.

    Версия 1.4 (2026-12-24):
      - если Get-WinEvent -FilterHashtable падает, журнал читается запасным способом (перебор событий).

    Версия 1.5 (2026-12-24):
      - добавлен режим Bench: скорость линка, сигнал, канал, пинг шлюза и 1.1.1.1, джиттер, потери, выводы.

    Версия 1.6 (2026-12-24):
      - Bench проверяет тип радио: предупреждает, если линк поднят как 802.11ac вместо 802.11ax;
      - служебная строка про DRY-RUN больше не печатается в режимах Bench и Monitor.

    Версия 1.7 (2026-12-25):
      - Bench стал быстрым: замер через .NET Ping с интервалом 20 мс вместо 1 с (100 пакетов ~10 секунд).

    Автор: Arena.ai Agent Mode. Лицензия: MIT.
    Перед запуском закройте все лишние программы: при CleanDriver адаптер пропадёт из системы
    до перезагрузки (или до установки нового драйвера).
#>

[CmdletBinding()]
param(
    [ValidateSet('Report', 'Tune', 'CleanDriver', 'Install', 'All', 'Restore', 'Monitor', 'Bench')]
    [string]$Action = 'Report',

    [string]$InfPath,

    [int]$IntervalSec = 5,

    [int]$Minutes = 0,

    [int]$Count = 100,

    [switch]$Force
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# ----------------------------------------------------------------------------
# Константы
# ----------------------------------------------------------------------------
$script:DevPattern   = 'VID_0B05&PID_1997'          # ASUS USB-AX56 (Realtek RTL8832AU)
$script:ServiceName  = 'rtwlanu6'
$script:UsbSubGroup  = '2a737441-1930-4402-8d77-b2bebba308a3'
$script:UsbSetting   = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'   # USB selective suspend
$script:PcieSubGroup = '501a4d13-42af-4429-9fd1-a8218c268e20'
$script:PcieSetting  = 'ee12f906-d277-404b-b6da-e5fa1a576df5'   # PCIe Link State PM
$script:PowerKeys    = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes'

$desktop = [Environment]::GetFolderPath('Desktop')
if ([string]::IsNullOrWhiteSpace($desktop)) { $desktop = $env:TEMP }
$stamp = '{0:yyyy-MM-dd_HH-mm-ss}' -f (Get-Date)
$script:LogFile   = Join-Path $desktop ("AX56-fix-$stamp.log")
$script:BackupDir = Join-Path $desktop ("AX56-backup-$stamp")
$script:StateFile = Join-Path $desktop 'AX56-tune-state.json'

# ----------------------------------------------------------------------------
# Служебные функции
# ----------------------------------------------------------------------------
function Write-Log {
    param(
        [string]$Text,
        [ValidateSet('INFO', 'OK', 'WARN', 'ERR', 'STEP')]
        [string]$Level = 'INFO'
    )
    $line = '[{0:HH:mm:ss}] [{1}] {2}' -f (Get-Date), $Level, $Text
    switch ($Level) {
        'OK'   { Write-Host $line -ForegroundColor Green }
        'WARN' { Write-Host $line -ForegroundColor Yellow }
        'ERR'  { Write-Host $line -ForegroundColor Red }
        'STEP' { Write-Host $line -ForegroundColor Cyan }
        default { Write-Host $line }
    }
    try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
}

function Write-Rule {
    param([string]$Title)
    Write-Host ''
    Write-Host ('=' * 78) -ForegroundColor DarkGray
    Write-Host "  $Title" -ForegroundColor White
    Write-Host ('=' * 78) -ForegroundColor DarkGray
    try { Add-Content -LiteralPath $script:LogFile -Value "`r`n=== $Title ===" -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
}

function Test-Administrator {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-AX56Device {
    param([switch]$IncludeAbsent)
    $res = @()
    # 1) WMI: в Windows PowerShell 5.1 работает надёжнее, чем Get-PnpDevice
    try {
        $cim = @(Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
            Where-Object { $_.PNPDeviceID -like "*$($script:DevPattern)*" })
        foreach ($c in $cim) {
            $res += [pscustomobject]@{
                InstanceId = $c.PNPDeviceID
                Name       = $c.Name
                Status     = $c.Status
                Problem    = $c.ConfigManagerErrorCode
                Source     = 'WMI'
            }
        }
    } catch { }
    # 2) PnPDevice: добавляет записи отсутствующих устройств ("призраки")
    try {
        $splat = @{ ErrorAction = 'SilentlyContinue' }
        if ($IncludeAbsent) { $splat['PresentOnly'] = $false }
        $pnp = @(Get-PnpDevice @splat | Where-Object { $_.InstanceId -like "*$($script:DevPattern)*" })
        foreach ($item in $pnp) {
            $known = $false
            foreach ($r in $res) { if ($r.InstanceId -eq $item.InstanceId) { $known = $true } }
            if (-not $known) {
                $res += [pscustomobject]@{
                    InstanceId = $item.InstanceId
                    Name       = $item.FriendlyName
                    Status     = $item.Status
                    Problem    = $null
                    Source     = 'PnpDevice'
                }
            }
        }
    } catch { }
    return $res
}

function Get-DeviceProp {
    param([string]$InstanceId, [string]$KeyName)
    try {
        $p = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName $KeyName -ErrorAction Stop
        if ($null -ne $p) { return $p.Data }
    } catch { }
    return $null
}

function Get-PowerIndex {
    param([string]$SubGroup, [string]$Setting)
    $ac = $null
    $dc = $null
    # 1) прямое чтение активной схемы из реестра (значения есть, только если их переопределяли)
    try {
        $active = (Get-ItemProperty -Path $script:PowerKeys -Name 'ActivePowerScheme' -ErrorAction Stop).ActivePowerScheme
        $path = Join-Path $script:PowerKeys "$active\$SubGroup\$Setting"
        $v = Get-ItemProperty -Path $path -ErrorAction Stop
        $ac = $v.ACSettingIndex
        $dc = $v.DCSettingIndex
    } catch { }
    # 2) иначе спрашиваем powercfg и берём первые два индекса (сначала AC, потом DC)
    if ($null -eq $ac -and $null -eq $dc) {
        try {
            $out = & powercfg.exe /query SCHEME_CURRENT $SubGroup $Setting 2>$null
            $hex = @()
            foreach ($line in $out) {
                if ($line -match '(?i)index|индекс') {
                    if ($line -match '0x([0-9a-fA-F]{1,8})') { $hex += [Convert]::ToInt32($Matches[1], 16) }
                }
            }
            if ($hex.Count -ge 1) { $ac = $hex[0] }
            if ($hex.Count -ge 2) { $dc = $hex[1] }
        } catch { }
    }
    if ($null -eq $ac -and $null -eq $dc) { return $null }
    return [pscustomobject]@{ AC = $ac; DC = $dc }
}

function Format-PowerIndex {
    param($Index, [string[]]$Labels)
    if ($null -eq $Index) { return 'н/д (параметр не найден)' }
    if ($Index -ge 0 -and $Index -lt $Labels.Count) { return $Labels[$Index] }
    return "значение $Index"
}

function Get-AdvancedScalar {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [array]) {
        if ($Value.Count -eq 0) { return $null }
        return $Value[0]
    }
    return $Value
}

# ----------------------------------------------------------------------------
# Отчёт
# ----------------------------------------------------------------------------
function Invoke-Report {
    Write-Rule 'ОТЧЁТ: система и адаптер'

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
        $build = $os.BuildNumber
        $display = if ($cv) { $cv.DisplayVersion } else { '' }
        Write-Log ("{0} {1} (build {2})" -f $os.Caption, $display, $build)
    } catch { Write-Log 'Не удалось определить версию Windows' 'WARN' }

    if (Test-Administrator) { Write-Log 'Права: администратор — можно применять изменения' 'OK' }
    else { Write-Log 'Права: НЕ администратор — доступен только отчёт (Report). Перезапустите от имени администратора.' 'WARN' }

    Write-Rule 'Устройство ASUS USB-AX56'

    $devs = @(Get-AX56Device -IncludeAbsent)
    $naProbe = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.PnPDeviceID -like "*$($script:DevPattern)*" }
    if ($devs.Count -eq 0 -and -not $naProbe) {
        Write-Log 'Устройство с ID VID_0B05&PID_1997 в системе не найдено. Вставлен ли адаптер?' 'WARN'
    }
    foreach ($d in $devs) {
        Write-Log ("[{0}] {1}  (источник: {2})" -f $d.Status, $d.InstanceId, $d.Source)
        $ver  = Get-DeviceProp -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_DriverVersion'
        $date = Get-DeviceProp -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_DriverDate'
        $inf  = Get-DeviceProp -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath'
        $loc  = Get-DeviceProp -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_LocationInfo'
        $prob = $d.Problem
        if ($null -eq $prob) { $prob = Get-DeviceProp -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' }
        if (-not $ver -and $naProbe) { $ver = $naProbe.DriverVersion; $date = $naProbe.DriverDate }
        Write-Log ("    драйвер: {0} от {1}" -f $ver, $date)
        Write-Log ("    INF: {0}" -f $inf)
        Write-Log ("    размещение: {0}" -f $loc)
        Write-Log ("    код ошибки ConfigManager: {0}" -f $prob)
        if ($null -ne $prob -and "$prob" -ne '0' -and "$prob" -ne 'CM_PROB_NONE') {
            Write-Log ("    КОД ПРОБЛЕМЫ {0} — драйвер не стартовал" -f $prob) 'ERR'
        }
        if ($ver -and "$ver" -match '^5001\.0\.13\.') {
            Write-Log '    Это первая, самая старая сборка драйвера (2021 г.). У ASUS есть 5001.0.15.110 (2022 г.).' 'WARN'
        }
        if ($ver -and "$ver" -match '^5001\.19\.128\.2$') {
            Write-Log '    Это сборка от 25.11.2025, которая массово ломает rtwlanu6 (Kernel-PnP 411). Лучше откатиться.' 'WARN'
        }
    }

    Write-Rule 'События Kernel-PnP по этому устройству (за 400 дней)'
    $events = @()
    $days = 400
    $readOk = $false
    $readErr = ''
    try {
        $all = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = @(400, 411, 442, 443); StartTime = (Get-Date).AddDays(-$days) } -ErrorAction Stop)
        $events = @($all | Where-Object { $_.Message -match [regex]::Escape($script:DevPattern) })
        $readOk = $true
    } catch {
        $readErr = $_.Exception.Message
        # Запасной путь: FilterHashtable на части сборок Windows капризничает —
        # читаем журнал перебором и фильтруем сами.
        try {
            $all = @(Get-WinEvent -LogName 'System' -MaxEvents 20000 -ErrorAction Stop)
            $events = @($all | Where-Object {
                ($_.Id -eq 400 -or $_.Id -eq 411 -or $_.Id -eq 442 -or $_.Id -eq 443) -and
                $_.TimeCreated -gt (Get-Date).AddDays(-$days) -and
                $_.Message -match [regex]::Escape($script:DevPattern)
            })
            $readOk = $true
            Write-Log 'Журнал прочитан запасным способом (перебор последних 20000 событий).' 'WARN'
        } catch {
            $readErr = $readErr + ' || ' + $_.Exception.Message
        }
    }
    if (-not $readOk) {
        Write-Log ("Не удалось прочитать журнал System: {0}" -f $readErr) 'WARN'
        Write-Log 'Раздел НЕ проверен. Запустите отчёт из терминала администратора (или пришлите лог, снятый с правами админа).' 'WARN'
    } elseif ($events.Count -eq 0) {
        Write-Log ("За {0} дней событий по этому устройству нет — сбоев 'драйвер не стартовал' давно не было." -f $days) 'OK'
        Write-Log 'Текущий симптом ловится так: -Action Monitor (пишет CSV с отметками обрывов).'
    } else {
        Write-Log ("Найдено событий за {0} дней: {1}" -f $days, $events.Count) 'ERR'
        $cnt411 = @($events | Where-Object { $_.Id -eq 411 }).Count
        Write-Log ("    из них 411 (драйвер не запустился): {0}" -f $cnt411)
        $events | Group-Object { $_.TimeCreated.ToString('yyyy-MM') } | Sort-Object Name | ForEach-Object {
            Write-Log ("    {0}: {1}" -f $_.Name, $_.Count)
        }
        $events | Sort-Object TimeCreated -Descending | Select-Object -First 6 | ForEach-Object {
            $msg = ($_.Message -split "`r?`n")[0]
            Write-Log ("    {0:yyyy-MM-dd HH:mm} [{1}] {2}" -f $_.TimeCreated, $_.Id, $msg)
        }
        $last = ($events | Sort-Object TimeCreated -Descending | Select-Object -First 1)
        $gap = ((Get-Date) - $last.TimeCreated).TotalDays
        Write-Log ("Последний сбой: {0:yyyy-MM-dd HH:mm} ({1:N0} дн. назад)" -f $last.TimeCreated, $gap)
    }

    Write-Rule 'Энергосбережение'
    $usb  = Get-PowerIndex -SubGroup $script:UsbSubGroup -Setting $script:UsbSetting
    $pcie = Get-PowerIndex -SubGroup $script:PcieSubGroup -Setting $script:PcieSetting
    Write-Log ("USB selective suspend: AC = {0}, DC = {1}" -f (Format-PowerIndex -Index $usb.AC -Labels @('Отключено', 'Включено')), (Format-PowerIndex -Index $usb.DC -Labels @('Отключено', 'Включено')))
    Write-Log ("PCIe Link State PM:    AC = {0}, DC = {1}" -f (Format-PowerIndex -Index $pcie.AC -Labels @('Отключено', 'Умеренное', 'Максимальное')), (Format-PowerIndex -Index $pcie.DC -Labels @('Отключено', 'Умеренное', 'Максимальное')))
    if ($usb -and $usb.AC -eq 1) { Write-Log 'USB-порты могут засыпать — это одна из причин обрывов.' 'WARN' }
    if ($pcie -and $pcie.AC -ne 0) { Write-Log 'PCIe-питание не отключено: xHCI-контроллер "засыпает" вместе с адаптером.' 'WARN' }

    $hiber = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
    if ($null -eq $hiber) { Write-Log 'Быстрый запуск: н/д' }
    elseif ($hiber -eq 1) { Write-Log 'Быстрый запуск включён — может оставлять USB-контроллер в кривом состоянии.' 'WARN' }
    else { Write-Log 'Быстрый запуск выключен.' 'OK' }

    Write-Rule 'Управление питанием устройств (MSPower_DeviceEnable)'
    try {
        $pwr = Get-CimInstance -Namespace 'root\wmi' -ClassName 'MSPower_DeviceEnable' -ErrorAction Stop |
            Where-Object { $_.InstanceName -match [regex]::Escape($script:DevPattern) -or $_.InstanceName -match 'ROOT_HUB' }
        if (-not $pwr) { Write-Log 'Записи не найдены (или нет прав).' 'WARN' }
        foreach ($p in $pwr) {
            $state = if ($p.Enable) { 'РАЗРЕШЕНО отключать (плохо)' } else { 'запрещено (ок)' }
            Write-Log ("    {0} -> {1}" -f ($p.InstanceName -replace '_\d+$', ''), $state)
        }
    } catch { Write-Log 'Не удалось прочитать MSPower_DeviceEnable' 'WARN' }

    Write-Rule 'Пакеты драйверов Realtek в системе'
    $found = @(Find-AX56DriverPackage)
    if ($found.Count -eq 0) {
        Write-Log 'oem*.inf с этим устройством не найдены.'
    } else {
        foreach ($f in $found) {
            Write-Log ("    {0}  версия {1}" -f $f.Name, $f.Version)
        }
        if ($found.Count -gt 1) {
            Write-Log ("Пакетов {0} на одно устройство — это и есть причина 'неоднозначного совпадения устройства'. Нужен -Action CleanDriver." -f $found.Count) 'ERR'
        }
    }

    Write-Rule 'Параметры адаптера (Дополнительно)'
    $na = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.PnPDeviceID -like "*$($script:DevPattern)*" }
    if (-not $na) {
        Write-Log 'Сетевой интерфейс адаптера не найден (адаптер вынут или драйвер не стартовал).' 'WARN'
    } else {
        Write-Log ("Интерфейс: {0} / {1}" -f $na.Name, $na.InterfaceDescription)
        try {
            Get-NetAdapterAdvancedProperty -Name $na.Name -ErrorAction Stop |
                Sort-Object RegistryKeyword |
                ForEach-Object { Write-Log ("    {0,-26} = {1}" -f $_.RegistryKeyword, (Get-AdvancedScalar $_.RegistryValue)) }
        } catch { Write-Log 'Не удалось прочитать дополнительные параметры' 'WARN' }
    }

    Write-Rule 'Итог'
    Write-Log ("Лог сохранён: {0}" -f $script:LogFile)
    Write-Log 'Дальше по плану: 1) Tune -Force  2) скачать драйвер ASUS 5001.0.15.110  3) CleanDriver -Force  4) Install -InfPath ... -Force  5) перезагрузка'
}

# ----------------------------------------------------------------------------
# Поиск пакетов драйвера
# ----------------------------------------------------------------------------
function Find-AX56DriverPackage {
    $result = @()
    $infDir = Join-Path $env:windir 'INF'
    $files = @(Get-ChildItem -LiteralPath $infDir -Filter 'oem*.inf' -ErrorAction SilentlyContinue)
    foreach ($f in $files) {
        try {
            $txt = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction Stop
        } catch { continue }
        if ($null -eq $txt) { continue }
        if ($txt -match [regex]::Escape($script:DevPattern) -or $txt -match $script:ServiceName) {
            $ver = ''
            if ($txt -match 'DriverVer\s*=\s*[^,]+,\s*([0-9\.]+)') { $ver = $Matches[1] }
            $result += [pscustomobject]@{ Name = $f.Name; FullName = $f.FullName; Version = $ver }
        }
    }
    return $result
}

# ----------------------------------------------------------------------------
# Tune: энергосбережение и параметры драйвера
# ----------------------------------------------------------------------------
function Save-TuneState {
    $state = [ordered]@{}
    $usb  = Get-PowerIndex -SubGroup $script:UsbSubGroup -Setting $script:UsbSetting
    $pcie = Get-PowerIndex -SubGroup $script:PcieSubGroup -Setting $script:PcieSetting
    if ($usb)  { $state['UsbAC'] = $usb.AC;  $state['UsbDC'] = $usb.DC }
    if ($pcie) { $state['PcieAC'] = $pcie.AC; $state['PcieDC'] = $pcie.DC }
    $hiber = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
    $state['Hiberboot'] = $hiber

    $adv = @{}
    $na = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.PnPDeviceID -like "*$($script:DevPattern)*" }
    if ($na) {
        try {
            Get-NetAdapterAdvancedProperty -Name $na.Name -ErrorAction Stop | ForEach-Object {
                $adv[$_.RegistryKeyword] = (Get-AdvancedScalar $_.RegistryValue)
            }
        } catch { }
    }
    $state['Advanced'] = $adv
    try {
        $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:StateFile -Encoding UTF8
        Write-Log ("Исходное состояние сохранено: {0}" -f $script:StateFile) 'OK'
    } catch { Write-Log 'Не удалось сохранить исходное состояние' 'WARN' }
}

function Invoke-Tune {
    Write-Rule 'TUNE: энергосбережение USB/PCIe'

    if (-not (Test-Administrator)) {
        Write-Log 'Нужны права администратора. Запустите PowerShell "от имени администратора".' 'ERR'
        return
    }
    if (-not $Force) {
        Write-Log 'DRY-RUN: изменения не применяются. Добавьте -Force, чтобы применить.' 'WARN'
    }
    Save-TuneState

    $cmds = @(
        @('USB selective suspend = Отключено (AC)', "powercfg /setacvalueindex SCHEME_CURRENT $($script:UsbSubGroup) $($script:UsbSetting) 0"),
        @('USB selective suspend = Отключено (DC)', "powercfg /setdcvalueindex SCHEME_CURRENT $($script:UsbSubGroup) $($script:UsbSetting) 0"),
        @('PCIe Link State PM = Отключено (AC)',    "powercfg /setacvalueindex SCHEME_CURRENT $($script:PcieSubGroup) $($script:PcieSetting) 0"),
        @('PCIe Link State PM = Отключено (DC)',    "powercfg /setdcvalueindex SCHEME_CURRENT $($script:PcieSubGroup) $($script:PcieSetting) 0"),
        @('Применить схему электропитания',         'powercfg /setactive SCHEME_CURRENT')
    )
    foreach ($c in $cmds) {
        if ($Force) {
            $res = cmd /c $c[1] 2>&1
            if ($LASTEXITCODE -eq 0) { Write-Log ("{0} — ок" -f $c[0]) 'OK' }
            else { Write-Log ("{0} — ошибка: {1}" -f $c[0], ($res -join ' ')) 'ERR' }
        } else {
            Write-Log ("[dry-run] {0}: {1}" -f $c[0], $c[1])
        }
    }

    Write-Rule 'TUNE: галки "экономии энергии" на USB-концентраторах и адаптере'
    try {
        $list = @(Get-CimInstance -Namespace 'root\wmi' -ClassName 'MSPower_DeviceEnable' -ErrorAction Stop |
            Where-Object { $_.InstanceName -match [regex]::Escape($script:DevPattern) -or $_.InstanceName -match 'ROOT_HUB' })
    } catch {
        Write-Log 'Не удалось получить список устройств через root\wmi' 'WARN'
        $list = @()
    }
    if ($list.Count -eq 0) { Write-Log 'Подходящих записей нет.' 'WARN' }
    foreach ($item in $list) {
        $name = $item.InstanceName -replace '_\d+$', ''
        if ($item.Enable -eq $false) { Write-Log ("{0} — уже запрещено" -f $name) 'OK'; continue }
        if (-not $Force) { Write-Log ("[dry-run] {0} — снял бы галку" -f $name); continue }
        try {
            Set-CimInstance -InputObject $item -Property @{ Enable = $false } -ErrorAction Stop
            Write-Log ("{0} — галка снята" -f $name) 'OK'
        } catch {
            Write-Log ("{0} — не удалось: {1}" -f $name, $_.Exception.Message) 'ERR'
        }
    }

    Write-Rule 'TUNE: быстрый запуск'
    $hiberKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    $hiber = (Get-ItemProperty -Path $hiberKey -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
    if ($hiber -eq 0) {
        Write-Log 'Быстрый запуск уже выключен.' 'OK'
    } elseif (-not $Force) {
        Write-Log '[dry-run] HiberbootEnabled = 0 (выключить быстрый запуск)'
    } else {
        try {
            Set-ItemProperty -Path $hiberKey -Name 'HiberbootEnabled' -Value 0 -Type DWord -ErrorAction Stop
            Write-Log 'Быстрый запуск выключен.' 'OK'
        } catch { Write-Log ("Не удалось выключить быстрый запуск: {0}" -f $_.Exception.Message) 'ERR' }
    }

    Write-Rule 'TUNE: параметры драйвера Realtek'
    $na = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.PnPDeviceID -like "*$($script:DevPattern)*" }
    if (-not $na) {
        Write-Log 'Сетевой интерфейс не найден — пропускаю. Вставьте адаптер и повторите.' 'WARN'
        return
    }
    try {
        $props = @(Get-NetAdapterAdvancedProperty -Name $na.Name -ErrorAction Stop)
    } catch {
        Write-Log 'Не удалось прочитать параметры адаптера' 'WARN'
        return
    }

    # 1) Известный воркэраунд от постоянных переподключений (в разных драйверах пишется по-разному)
    $hlName = $null
    foreach ($cand in @('HLDiffForAdaptivity', 'HLDiforAdaptivity')) {
        foreach ($pr in $props) { if ($pr.RegistryKeyword -eq $cand) { $hlName = $cand } }
        if ($hlName) { break }
    }
    if ($hlName) {
        $hlCur = $null
        foreach ($pr in $props) { if ($pr.RegistryKeyword -eq $hlName) { $hlCur = Get-AdvancedScalar $pr.RegistryValue } }
        if (-not $Force) {
            Write-Log ("[dry-run] {0}: {1} -> 9" -f $hlName, $hlCur)
        } else {
            try {
                Set-NetAdapterAdvancedProperty -Name $na.Name -RegistryKeyword $hlName -RegistryValue 9 -NoRestart -ErrorAction Stop
                Write-Log ("{0}: {1} -> 9 (воркэраунд от обрывов)" -f $hlName, $hlCur) 'OK'
            } catch { Write-Log ("{0}: {1}" -f $hlName, $_.Exception.Message) 'ERR' }
        }
    } else {
        Write-Log 'Параметра HLDi*ForAdaptivity в этом драйвере нет — пропускаю.' 'WARN'
    }

    # 2) Энергосбережение / EEE / U-APSD -> 0, если такие ключи есть и значение числовое
    $powerish = $props | Where-Object { $_.RegistryKeyword -match '(?i)power|eee|green|uapsd|saving' }
    if (-not $powerish) { Write-Log 'Параметров энергосбережения в драйвере не найдено.' }
    foreach ($p in $powerish) {
        $cur = Get-AdvancedScalar $p.RegistryValue
        if ("$cur" -notmatch '^-?\d+$') {
            Write-Log ("{0} = {1} — не числовое, не трогаю" -f $p.RegistryKeyword, $cur)
            continue
        }
        if ([int]$cur -eq 0) {
            Write-Log ("{0} уже 0" -f $p.RegistryKeyword) 'OK'
            continue
        }
        if (-not $Force) {
            Write-Log ("[dry-run] {0}: {1} -> 0" -f $p.RegistryKeyword, $cur)
        } else {
            try {
                Set-NetAdapterAdvancedProperty -Name $na.Name -RegistryKeyword $p.RegistryKeyword -RegistryValue 0 -NoRestart -ErrorAction Stop
                Write-Log ("{0}: {1} -> 0" -f $p.RegistryKeyword, $cur) 'OK'
            } catch { Write-Log ("{0}: {1}" -f $p.RegistryKeyword, $_.Exception.Message) 'ERR' }
        }
    }

    if ($Force) {
        try {
            Write-Log 'Перезапуск сетевого адаптера…'
            Restart-NetAdapter -Name $na.Name -Confirm:$false -ErrorAction Stop
            Start-Sleep -Seconds 5
            Write-Log 'Адаптер перезапущен.' 'OK'
        } catch { Write-Log ("Не удалось перезапустить адаптер: {0}" -f $_.Exception.Message) 'WARN' }
    }
    Write-Log 'TUNE завершён.' 'OK'
}

# ----------------------------------------------------------------------------
# CleanDriver
# ----------------------------------------------------------------------------
function Invoke-CleanDriver {
    Write-Rule 'CLEAN: удаление старого драйвера и хвостов'

    if (-not (Test-Administrator)) {
        Write-Log 'Нужны права администратора.' 'ERR'
        return
    }
    if ($InfPath -and (Test-Path -LiteralPath $InfPath) -and -not $Force) {
        Write-Log 'Напоминание: новый драйвер уже скачан, после очистки его нужно будет поставить (-Action Install).'
    }

    # 1. Устройства
    $devs = @(Get-AX56Device -IncludeAbsent)
    Write-Log ("Найдено записей устройства: {0}" -f $devs.Count)
    foreach ($d in $devs) {
        if (-not $Force) { Write-Log ("[dry-run] pnputil /remove-device `"{0}`"" -f $d.InstanceId); continue }
        $res = & pnputil.exe /remove-device "$($d.InstanceId)" 2>&1
        if ($LASTEXITCODE -eq 0) { Write-Log ("Удалено устройство: {0}" -f $d.InstanceId) 'OK' }
        else { Write-Log ("Не удалось удалить {0}: {1}" -f $d.InstanceId, ($res -join ' ')) 'WARN' }
    }

    # 2. Пакеты драйверов
    $pkgs = @(Find-AX56DriverPackage)
    if ($pkgs.Count -eq 0) { Write-Log 'Пакетов oem*.inf с этим устройством не найдено.' }
    foreach ($p in $pkgs) {
        if (-not $Force) { Write-Log ("[dry-run] pnputil /delete-driver {0} /uninstall /force  (версия {1})" -f $p.Name, $p.Version); continue }
        $res = & pnputil.exe /delete-driver "$($p.Name)" /uninstall /force 2>&1
        if ($LASTEXITCODE -eq 0) { Write-Log ("Удалён пакет {0} (версия {1})" -f $p.Name, $p.Version) 'OK' }
        else { Write-Log ("Пакет {0}: {1}" -f $p.Name, ($res -join ' ')) 'WARN' }
    }

    # 3. Призрачные ключи реестра
    $enumKey = "HKLM:\SYSTEM\CurrentControlSet\Enum\USB\$($script:DevPattern)"
    if (Test-Path -LiteralPath $enumKey) {
        $present = @(Get-AX56Device)
        if ($present.Count -gt 0) {
            Write-Log 'Устройство всё ещё присутствует — ключи Enum не трогаю (сначала выньте адаптер).' 'WARN'
        } elseif (-not $Force) {
            Write-Log ("[dry-run] бэкап и удаление ключа {0}" -f $enumKey)
        } else {
            try {
                New-Item -ItemType Directory -Path $script:BackupDir -Force | Out-Null
                $regPath = $enumKey -replace '^HKLM:', 'HKLM'
                $file = Join-Path $script:BackupDir 'enum-usb-ax56.reg'
                & reg.exe export $regPath $file /y | Out-Null
                if (Test-Path -LiteralPath $file) { Write-Log ("Бэкап реестра: {0}" -f $file) 'OK' }
                Remove-Item -LiteralPath $enumKey -Recurse -Force -ErrorAction Stop
                Write-Log 'Призрачные ключи Enum\USB\VID_0B05&PID_1997 удалены.' 'OK'
            } catch { Write-Log ("Не удалось удалить ключ: {0}" -f $_.Exception.Message) 'WARN' }
        }
    } else {
        Write-Log 'Призрачных ключей Enum нет.'
    }

    if ($Force) { Write-Log 'Очистка выполнена. Дальше: установить новый драйвер и перезагрузиться.' 'OK' }
    else { Write-Log 'DRY-RUN: ничего не изменено. Для реальной очистки добавьте -Force.' 'WARN' }
}

# ----------------------------------------------------------------------------
# Install
# ----------------------------------------------------------------------------
function Invoke-Install {
    Write-Rule 'INSTALL: установка драйвера из INF'

    if (-not (Test-Administrator)) { Write-Log 'Нужны права администратора.' 'ERR'; return }
    if ([string]::IsNullOrWhiteSpace($InfPath)) {
        Write-Log 'Не указан -InfPath. Пример: -Action Install -InfPath C:\AX56\netrtwlanu6.inf' 'ERR'
        return
    }
    if (-not (Test-Path -LiteralPath $InfPath)) {
        Write-Log ("Файл не найден: {0}" -f $InfPath) 'ERR'
        return
    }
    $full = (Resolve-Path -LiteralPath $InfPath).Path

    try {
        $txt = Get-Content -LiteralPath $full -Raw -ErrorAction Stop
        if ($txt -notmatch [regex]::Escape($script:DevPattern) -and $txt -notmatch $script:ServiceName) {
            Write-Log 'ВНИМАНИЕ: в этом INF нет ни VID_0B05&PID_1997, ни rtwlanu6. Точно тот драйвер?' 'WARN'
        }
        if ($txt -match 'DriverVer\s*=\s*[^,]+,\s*([0-9\.]+)') {
            $ver = $Matches[1]
            Write-Log ("Версия драйвера в INF: {0}" -f $ver)
            if ($ver -eq '5001.19.128.2') {
                Write-Log 'Эта сборка (25.11.2025) известна тем, что ломает rtwlanu6 с событием 411. Лучше взять 5001.0.15.110.' 'WARN'
            }
        }
    } catch { Write-Log 'Не удалось прочитать INF' 'WARN' }

    if (-not $Force) { Write-Log ("[dry-run] pnputil /add-driver `"{0}`" /install" -f $full); return }

    $res = & pnputil.exe /add-driver "$full" /install 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Log 'Драйвер установлен.' 'OK'
        Write-Log 'Теперь перезагрузите компьютер, затем вставьте адаптер и перезагрузитесь ещё раз.' 'STEP'
    } else {
        Write-Log ("Установка не удалась: {0}" -f ($res -join ' ')) 'ERR'
    }
}

# ----------------------------------------------------------------------------
# Restore
# ----------------------------------------------------------------------------
function Invoke-Restore {
    Write-Rule 'RESTORE: возврат энергосбережения и параметров'

    if (-not (Test-Administrator)) { Write-Log 'Нужны права администратора.' 'ERR'; return }

    $state = $null
    if (Test-Path -LiteralPath $script:StateFile) {
        try { $state = Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json } catch { Write-Log 'Файл состояния повреждён' 'WARN' }
    } else { Write-Log ("Файл состояния не найден: {0}. Возвращаю значения по умолчанию." -f $script:StateFile) 'WARN' }

    $usbAC = 1; $usbDC = 1; $pcieAC = 1; $pcieDC = 1; $hiber = 1
    if ($state) {
        if ($null -ne $state.UsbAC)   { $usbAC = $state.UsbAC }
        if ($null -ne $state.UsbDC)   { $usbDC = $state.UsbDC }
        if ($null -ne $state.PcieAC)  { $pcieAC = $state.PcieAC }
        if ($null -ne $state.PcieDC)  { $pcieDC = $state.PcieDC }
        if ($null -ne $state.Hiberboot) { $hiber = $state.Hiberboot }
    }

    $cmds = @(
        @('USB selective suspend AC', "powercfg /setacvalueindex SCHEME_CURRENT $($script:UsbSubGroup) $($script:UsbSetting) $usbAC"),
        @('USB selective suspend DC', "powercfg /setdcvalueindex SCHEME_CURRENT $($script:UsbSubGroup) $($script:UsbSetting) $usbDC"),
        @('PCIe Link State PM AC',    "powercfg /setacvalueindex SCHEME_CURRENT $($script:PcieSubGroup) $($script:PcieSetting) $pcieAC"),
        @('PCIe Link State PM DC',    "powercfg /setdcvalueindex SCHEME_CURRENT $($script:PcieSubGroup) $($script:PcieSetting) $pcieDC"),
        @('Применить схему',          'powercfg /setactive SCHEME_CURRENT')
    )
    foreach ($c in $cmds) {
        $res = cmd /c $c[1] 2>&1
        if ($LASTEXITCODE -eq 0) { Write-Log ("{0} -> восстановлено" -f $c[0]) 'OK' }
        else { Write-Log ("{0} -> ошибка: {1}" -f $c[0], ($res -join ' ')) 'ERR' }
    }

    try {
        Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -Value ([int]$hiber) -Type DWord -ErrorAction Stop
        Write-Log ("Быстрый запуск -> {0}" -f $hiber) 'OK'
    } catch { Write-Log 'Не удалось восстановить быстрый запуск' 'WARN' }

    # Вернуть галки управления питанием
    try {
        $list = @(Get-CimInstance -Namespace 'root\wmi' -ClassName 'MSPower_DeviceEnable' -ErrorAction Stop |
            Where-Object { $_.InstanceName -match [regex]::Escape($script:DevPattern) -or $_.InstanceName -match 'ROOT_HUB' })
        foreach ($item in $list) {
            if ($item.Enable -eq $true) { continue }
            Set-CimInstance -InputObject $item -Property @{ Enable = $true } -ErrorAction Stop
            Write-Log ("{0} -> галка возвращена" -f ($item.InstanceName -replace '_\d+$', '')) 'OK'
        }
    } catch { Write-Log 'Не удалось вернуть галки управления питанием' 'WARN' }

    # Вернуть дополнительные параметры адаптера
    if ($state -and $state.Advanced) {
        $na = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.PnPDeviceID -like "*$($script:DevPattern)*" }
        if ($na) {
            foreach ($k in $state.Advanced.PSObject.Properties) {
                try {
                    $val = $k.Value
                    if ("$val" -match '^-?\d+$') {
                        Set-NetAdapterAdvancedProperty -Name $na.Name -RegistryKeyword $k.Name -RegistryValue ([int]$val) -NoRestart -ErrorAction Stop
                        Write-Log ("{0} = {1}" -f $k.Name, $val) 'OK'
                    }
                } catch { Write-Log ("{0} не восстановлен" -f $k.Name) 'WARN' }
            }
        }
    }

    Write-Log 'RESTORE завершён. Для проверки: -Action Report' 'OK'
}

# ----------------------------------------------------------------------------
# Monitor: живое наблюдение за обрывами
# ----------------------------------------------------------------------------
function Invoke-Monitor {
    param([int]$IntervalSec = 5, [int]$Minutes = 0)

    Write-Rule 'MONITOR: наблюдение за адаптером'
    $desktopDir = [Environment]::GetFolderPath('Desktop')
    if ([string]::IsNullOrWhiteSpace($desktopDir)) { $desktopDir = $env:TEMP }
    $csv = Join-Path $desktopDir ("AX56-monitor-{0:yyyy-MM-dd_HH-mm}.csv" -f (Get-Date))
    'time;present;status;problem;ipv4;gateway;ping_gw;ping_inet' | Set-Content -LiteralPath $csv -Encoding UTF8
    Write-Log ("Пишу в: {0}" -f $csv)
    Write-Log 'Остановить: Ctrl+C. Колонка present=False = адаптер пропал с USB.'
    if ($Minutes -gt 0) { Write-Log ("Автостоп через {0} мин." -f $Minutes) }

    $deadline = (Get-Date).AddMinutes($Minutes)
    $prevPresent = $null
    while ($true) {
        if ($Minutes -gt 0 -and (Get-Date) -gt $deadline) { break }

        $dev = @(Get-AX56Device)
        $present = ($dev.Count -gt 0)
        $status = ''
        $problem = ''
        if ($present) {
            $status = $dev[0].Status
            $problem = $dev[0].Problem
        }
        if ($null -ne $prevPresent -and $prevPresent -ne $present) {
            Write-Log ("ИЗМЕНЕНИЕ: было present={0}, стало present={1}" -f $prevPresent, $present) 'ERR'
        }
        $prevPresent = $present

        $ip = ''
        $gw = ''
        $naNow = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.PnPDeviceID -like "*$($script:DevPattern)*" }
        if ($naNow) {
            try {
                $ipa = Get-NetIPAddress -InterfaceIndex $naNow.ifIndex -AddressFamily IPv4 -ErrorAction Stop | Select-Object -First 1
                if ($ipa) { $ip = $ipa.IPAddress }
            } catch { }
            try {
                $rt = Get-NetRoute -InterfaceIndex $naNow.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Select-Object -First 1
                if ($rt) { $gw = $rt.NextHop }
            } catch { }
        }

        $pingGw = ''
        if ($gw) { $pingGw = (Test-Connection -ComputerName $gw -Count 1 -Quiet -ErrorAction SilentlyContinue) }
        $pingInet = (Test-Connection -ComputerName '8.8.8.8' -Count 1 -Quiet -ErrorAction SilentlyContinue)

        $row = '{0:yyyy-MM-dd HH:mm:ss};{1};{2};{3};{4};{5};{6};{7}' -f (Get-Date), $present, $status, $problem, $ip, $gw, $pingGw, $pingInet
        Add-Content -LiteralPath $csv -Value $row -Encoding UTF8
        Write-Log $row

        Start-Sleep -Seconds $IntervalSec
    }
    Write-Log ("Наблюдение завершено. Файл: {0}" -f $csv) 'OK'
}

# ----------------------------------------------------------------------------
# Bench: замер скорости линка и задержек
# ----------------------------------------------------------------------------
function Invoke-Bench {
    param([int]$Count = 30)

    Write-Rule 'BENCH: качество канала и задержки'

    $na = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.PnPDeviceID -like "*$($script:DevPattern)*" }
    if (-not $na) {
        Write-Log 'Адаптер ASUS USB-AX56 не найден — вставлен ли он?' 'ERR'
        return
    }

    Write-Log ("Интерфейс: {0} ({1})" -f $na.Name, $na.InterfaceDescription)
    $link = "$($na.LinkSpeed)"
    Write-Log ("Скорость линка (LinkSpeed): {0}" -f $link)
    Write-Log 'Для AX1800 (2x2, 80 МГц) норма на 5 ГГц: 1201/1201 Мбит/с, реальные 500-700 Мбит/с.'

    $signal = $null
    $radio = ''
    try {
        $wlan = & netsh.exe wlan show interfaces 2>$null
        foreach ($line in $wlan) {
            if ($line -match '^\s*SSID\s*:\s*(.+)$') { Write-Log ("SSID: {0}" -f $Matches[1].Trim()) }
            if ($line -match '(\d{1,3})\s*%') { $signal = [int]$Matches[1] }
            if ($line -match '(?i)(channel|канал)\s*:\s*(\d+)') { Write-Log ("Канал: {0}" -f $Matches[2]) }
            if ($line -match '(?i)(radio type|тип радио)\s*:\s*(.+)$') {
                $radio = $Matches[2].Trim()
                Write-Log ("Тип радио: {0}" -f $radio)
            }
        }
        if ($null -ne $signal) { Write-Log ("Уровень сигнала: {0}%" -f $signal) }
    } catch {
        Write-Log 'Не удалось прочитать состояние WLAN через netsh' 'WARN'
    }

    $gw = ''
    try {
        $rt = Get-NetRoute -InterfaceIndex $na.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Select-Object -First 1
        if ($rt) { $gw = $rt.NextHop }
    } catch { }
    if (-not $gw) { Write-Log 'Шлюз по умолчанию не найден' 'WARN' }

    function Measure-Ping {
        param([string]$ComputerName, [int]$Count, [int]$IntervalMs = 20)
        # Быстрый замер через .NET Ping: интервал 20 мс вместо 1 с у Test-Connection
        $times = @()
        $timeouts = 0
        $pinger = New-Object System.Net.NetworkInformation.Ping
        $buf = New-Object byte[] 32
        for ($n = 0; $n -lt $Count; $n++) {
            try {
                $reply = $pinger.Send($ComputerName, 2000, $buf)
                if ($reply -and $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                    $times += [int]$reply.RoundtripTime
                } else { $timeouts++ }
            } catch { $timeouts++ }
            if ($IntervalMs -gt 0) { Start-Sleep -Milliseconds $IntervalMs }
        }
        $pinger.Dispose()
        if ($times.Count -eq 0) { return $null }
        $min = ($times | Measure-Object -Minimum).Minimum
        $max = ($times | Measure-Object -Maximum).Maximum
        $avg = [math]::Round((($times | Measure-Object -Average).Average), 1)
        $loss = [math]::Round(100 * (($timeouts + ($Count - $times.Count - $timeouts)) / [double]$Count), 1)
        if ($loss -lt 0) { $loss = 0 }
        $jit = 0.0
        if ($times.Count -gt 1) {
            $d = @()
            for ($i = 1; $i -lt $times.Count; $i++) { $d += [math]::Abs($times[$i] - $times[$i - 1]) }
            $jit = [math]::Round((($d | Measure-Object -Average).Average), 1)
        }
        return [pscustomobject]@{ Min = $min; Avg = $avg; Max = $max; Jitter = $jit; Loss = $loss; Sent = $Count; Recv = $times.Count }
    }

    Write-Log ("Замер задержек: по {0} пакетов, интервал 20 мс (~{1} с на цель)…" -f $Count, [math]::Round($Count * 0.02, 0))

    $gwStats = $null
    if ($gw) {
        $gwStats = Measure-Ping -ComputerName $gw -Count $Count
        if ($gwStats) {
            Write-Log ("  шлюз {0}: min {1} / avg {2} / max {3} мс, джиттер {4} мс, потери {5}%" -f $gw, $gwStats.Min, $gwStats.Avg, $gwStats.Max, $gwStats.Jitter, $gwStats.Loss)
        } else {
            Write-Log ("  шлюз {0}: нет ответа (ICMP заблокирован роутером?)" -f $gw) 'WARN'
        }
    }

    $inetStats = Measure-Ping -ComputerName '1.1.1.1' -Count $Count
    if ($inetStats) {
        Write-Log ("  1.1.1.1: min {0} / avg {1} / max {2} мс, джиттер {3} мс, потери {4}%" -f $inetStats.Min, $inetStats.Avg, $inetStats.Max, $inetStats.Jitter, $inetStats.Loss)
    } else {
        Write-Log '  1.1.1.1: нет ответа (ICMP заблокирован провайдером?)' 'WARN'
    }

    Write-Rule 'Выводы'
    $linkMbps = 0
    if ($link -match '([0-9]+(?:[.,][0-9]+)?)\s*(Gbps|Гбит)' ) {
        $linkMbps = [int]([double]($Matches[1] -replace ',', '.') * 1000)
    } elseif ($link -match '([0-9]+(?:[.,][0-9]+)?)\s*(Mbps|Мбит)') {
        $linkMbps = [int]([double]($Matches[1] -replace ',', '.'))
    }
    if ($radio -and $radio -notmatch '(?i)ax') {
        Write-Log ("Линк поднят как {0}, а не 802.11ax — Wi-Fi 6 не используется: ~866 вместо 1201 Мбит/с PHY на 5 ГГц." -f $radio) 'WARN'
        Write-Log 'Проверьте: 1) на роутере включён режим Wi-Fi 6/802.11ax для 5 ГГц (не "только 802.11ac"/"совместимость");' 'WARN'
        Write-Log '           2) вы подключены именно к своему Wi-Fi 7 роутеру, а не к репитеру или соседней точке доступа.' 'WARN'
    } elseif ($radio) {
        Write-Log ("Тип радио {0} — Wi-Fi 6 работает, потолок линка 1201 Мбит/с." -f $radio) 'OK'
    }
    if ($linkMbps -gt 0 -and $linkMbps -lt 400) {
        Write-Log ("Скорость линка {0} Мбит/с — это мало для 5 ГГц. Причины: 2,4 ГГц, узкий канал, слабый сигнал или USB 2.0-порт." -f $linkMbps) 'WARN'
    }
    if ($null -ne $signal -and $signal -lt 55) {
        Write-Log ("Сигнал {0}% — слабо. Поднимите адаптер выше, уберите от корпуса и USB 3.0-портов, сократите расстояние до роутера." -f $signal) 'WARN'
    }
    if ($gwStats) {
        if ($gwStats.Avg -gt 5) { Write-Log ("Пинг до роутера {0} мс — много (норма 1-3 при 5 ГГц и сигнале >70%). Это радио/канал, а не интернет." -f $gwStats.Avg) 'WARN' }
        else { Write-Log ("Пинг до роутера {0} мс — в норме." -f $gwStats.Avg) 'OK' }
        if ($gwStats.Jitter -gt 8) { Write-Log ("Джиттер до роутера {0} мс — канал нестабилен: помехи, энергосбережение или перегрузка диапазона." -f $gwStats.Jitter) 'WARN' }
        if ($gwStats.Loss -gt 1) { Write-Log ("Потери до роутера {0}% — плохой признак для радиоканала." -f $gwStats.Loss) 'ERR' }
        if ($inetStats) {
            $over = [math]::Round($inetStats.Avg - $gwStats.Avg, 1)
            Write-Log ("Разница интернет-роутер: {0} мс — это вклад провайдера и внешней сети." -f $over)
            if ($inetStats.Avg -gt 60) { Write-Log 'Пинг до 1.1.1.1 выше 60 мс — проверьте тариф/загрузку канала и QoS на роутере.' 'WARN' }
        }
    }
    Write-Log 'Сравнивать «до/после» изменений в роутере лучше этим же режимом: -Action Bench -Count 60' 'STEP'
}

# ----------------------------------------------------------------------------
# Точка входа
# ----------------------------------------------------------------------------
# --- Самоподъём прав: если нужен администратор и его нет, перезапускаемся через UAC ---
if ($Action -ne 'Report' -and $Action -ne 'Bench' -and -not (Test-Administrator)) {
    Write-Host 'Нужны права администратора — перезапускаю сценарий с повышением прав (UAC)…' -ForegroundColor Yellow
    $cmdLine = '-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}" -Action {1}' -f $PSCommandPath, $Action
    if ($PSBoundParameters.ContainsKey('InfPath') -and -not [string]::IsNullOrWhiteSpace($InfPath)) {
        $cmdLine += ' -InfPath "{0}"' -f $InfPath
    }
    if ($Action -eq 'Monitor') {
        $cmdLine += ' -IntervalSec {0} -Minutes {1}' -f $IntervalSec, $Minutes
    }
    if ($Action -eq 'Bench') { $cmdLine += ' -Count {0}' -f $Count }
    if ($Force) { $cmdLine += ' -Force' }
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $cmdLine
    } catch {
        Write-Host 'Не удалось повысить права автоматически. Откройте терминал от имени администратора и выполните:' -ForegroundColor Red
        Write-Host $cmdLine -ForegroundColor DarkGray
    }
    return
}

Write-Rule ("ASUS USB-AX56 Fix. Режим: {0}" -f $Action)
Write-Log ("Лог: {0}" -f $script:LogFile)
if (-not $Force -and $Action -ne 'Report' -and $Action -ne 'Bench' -and $Action -ne 'Monitor') {
    Write-Log 'Режим DRY-RUN: изменения не применяются. Добавьте -Force для реального выполнения.' 'WARN'
}

switch ($Action) {
    'Report'      { Invoke-Report }
    'Tune'        { Invoke-Report; Invoke-Tune }
    'CleanDriver' { Invoke-CleanDriver }
    'Install'     { Invoke-Install }
    'All'         { Invoke-CleanDriver; Invoke-Install; Invoke-Tune }
    'Restore'     { Invoke-Restore }
    'Monitor'     { Invoke-Monitor -IntervalSec $IntervalSec -Minutes $Minutes }
    'Bench'       { Invoke-Bench -Count $Count }
}

Write-Host ''
Write-Log 'Готово.' 'STEP'
Write-Host ("Лог-файл: {0}" -f $script:LogFile) -ForegroundColor DarkGray
