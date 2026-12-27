# Temp verification script: drive Mediary through CDP and capture a screenshot.
param(
  [string]$Url = 'http://127.0.0.1:8891/?demo=1',
  [int]$Port = 9333,
  [int]$WaitSeconds = 8,
  [string]$Out = ($env:USERPROFILE + '\Desktop\Mediary\_cdp-shot.png'),
  [string]$Script = '',
  [string]$Eval = '',
  [string]$EvalAfter = ''
)

$edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
if (-not (Test-Path $edge)) { $edge = 'C:\Program Files\Microsoft\Edge\Application\msedge.exe' }

$args = @(
  '--headless=new',
  '--disable-gpu',
  '--no-first-run',
  '--no-default-browser-check',
  # 每次用全新的配置目录：否则 Flutter Web 的 Service Worker 会把上一版
  # main.dart.js 从缓存里端出来，截图看到的是旧界面（这个坑踩过一次）。
  '--guest',
  '--disable-sync',
  '--disable-features=msEdgeIdentityFloatingReauth',
  "--remote-debugging-port=$Port",
  '--window-size=1600,1000',
  $Url
)
$proc = Start-Process -FilePath $edge -ArgumentList $args -PassThru
Start-Sleep -Seconds 3

$targets = Invoke-RestMethod "http://127.0.0.1:$Port/json" -TimeoutSec 10
$page = $targets | Where-Object { $_.type -eq 'page' } | Select-Object -First 1
if (-not $page) { Write-Host 'no page target'; exit 1 }

$ws = [System.Net.WebSockets.ClientWebSocket]::new()
$ws.ConnectAsync([Uri]$page.webSocketDebuggerUrl, [System.Threading.CancellationToken]::None).Wait()

$script:cid = 1

function Send-Cdp([string]$method, $params) {
  $id = $script:cid
  $script:cid = $id + 1
  $payload = @{ id = $id; method = $method; params = $params } | ConvertTo-Json -Depth 8 -Compress
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
  $ws.SendAsync([System.ArraySegment[byte]]::new($bytes), [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [System.Threading.CancellationToken]::None).Wait()
  return $id
}

function Receive-Until([int]$wantId, [int]$timeoutMs = 60000) {
  $deadline = (Get-Date).AddMilliseconds($timeoutMs)
  $buffer = New-Object byte[] 65536
  while ((Get-Date) -lt $deadline) {
    $sb = [System.Text.StringBuilder]::new()
    $res = $null
    do {
      $seg = [System.ArraySegment[byte]]::new($buffer)
      $task = $ws.ReceiveAsync($seg, [System.Threading.CancellationToken]::None)
      $task.Wait(5000) | Out-Null
      if (-not $task.IsCompleted) { continue }
      $res = $task.Result
      [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($buffer, 0, $res.Count))
    } while (-not $res.EndOfMessage)

    $text = $sb.ToString()
    try { $msg = $text | ConvertFrom-Json } catch { continue }
    if ($msg.id -eq $wantId) { return $msg }
    if ($msg.method -eq 'Runtime.exceptionThrown') {
      Write-Host "[exception] $($msg.params.exceptionDetails.text) $($msg.params.exceptionDetails.exception.description)"
    }
  }
  return $null
}

function Click-At([double]$x, [double]$y, [int]$mods = 0) {
  Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mouseMoved'; x = $x; y = $y; button = 'none'; buttons = 0; modifiers = $mods } | Out-Null
  Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mousePressed'; x = $x; y = $y; button = 'left'; buttons = 1; clickCount = 1; modifiers = $mods } | Out-Null
  Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mouseReleased'; x = $x; y = $y; button = 'left'; buttons = 0; clickCount = 1; modifiers = $mods } | Out-Null
}

function Send-Key([string]$k) {
  $vk = 0
  $code = $k
  if ($k -eq ' ' -or $k -eq 'space') { $vk = 32; $k = ' '; $code = 'Space' }
  elseif ($k -eq '/') { $vk = 191; $code = 'Slash' }
  elseif ($k -eq 'Escape') { $vk = 27; $code = 'Escape' }
  elseif ($k.Length -eq 1 -and $k -match '[a-zA-Z]') {
    $vk = 65 + ([int][char]$k.ToUpper() - 65)
    $code = 'Key' + $k.ToUpper()
  }
  Send-Cdp 'Input.dispatchKeyEvent' @{ type = 'keyDown'; key = $k; code = $code; windowsVirtualKeyCode = $vk; nativeVirtualKeyCode = $vk; text = $(if ($k.Length -eq 1) { $k } else { '' }) } | Out-Null
  Send-Cdp 'Input.dispatchKeyEvent' @{ type = 'keyUp'; key = $k; code = $code; windowsVirtualKeyCode = $vk; nativeVirtualKeyCode = $vk } | Out-Null
}

function Save-Shot([string]$path) {
  $sid = Send-Cdp 'Page.captureScreenshot' @{ format = 'png'; captureBeyondViewport = $false }
  $res = Receive-Until $sid -timeoutMs 40000
  if ($res -and $res.result.data) {
    [System.IO.File]::WriteAllBytes($path, [System.Convert]::FromBase64String($res.result.data))
    Write-Host "saved $path"
  } else {
    Write-Host "screenshot failed $path"
  }
}

function Eval-Js([string]$expr) {
  $sid = Send-Cdp 'Runtime.evaluate' @{ expression = $expr; returnByValue = $true; awaitPromise = $true }
  $res = Receive-Until $sid -timeoutMs 20000
  if ($res -and $res.result.result) { Write-Host "eval => $($res.result.result.value)" }
  elseif ($res -and $res.result.exceptionDetails) { Write-Host "eval !! $($res.result.exceptionDetails.text)" }
  elseif ($res) { Write-Host "eval raw => $($res | ConvertTo-Json -Depth 8 -Compress)" }
  else { Write-Host 'eval => (no result)' }
}

Send-Cdp 'Runtime.enable' @{} | Out-Null
Send-Cdp 'Page.enable' @{} | Out-Null
Start-Sleep -Seconds $WaitSeconds

if ($Eval -ne '') { Eval-Js $Eval }

if ($Script -ne '') {
  foreach ($op in $Script.Split(';')) {
    if ($op.Trim() -eq '') { continue }
    $kind = $op.Substring(0, 2)
    $val = $op.Substring(2)
    switch ($kind) {
      'c:' {
        $xy = $val.Split(',')
        Click-At ([double]$xy[0]) ([double]$xy[1]) 0
        Write-Host "click $val"
      }
      'r:' {
        # 右键：验证应用自己的菜单有没有接住，以及浏览器菜单有没有被掐掉。
        $xy = $val.Split(',')
        $x = [double]$xy[0]; $y = [double]$xy[1]
        Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mouseMoved'; x = $x; y = $y; button = 'none'; buttons = 0 } | Out-Null
        Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mousePressed'; x = $x; y = $y; button = 'right'; buttons = 2; clickCount = 1 } | Out-Null
        Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mouseReleased'; x = $x; y = $y; button = 'right'; buttons = 0; clickCount = 1 } | Out-Null
        Write-Host "right $val"
      }
      'R:' {
        # 照抄 Click-At 的报文形状，只换按键：左键能通，右键就该能通。
        $xy = $val.Split(',')
        $x = [double]$xy[0]; $y = [double]$xy[1]
        Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mouseMoved'; x = $x; y = $y; button = 'none'; buttons = 0; modifiers = 0 } | Out-Null
        Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mousePressed'; x = $x; y = $y; button = 'right'; buttons = 2; clickCount = 1; modifiers = 0 } | Out-Null
        Send-Cdp 'Input.dispatchMouseEvent' @{ type = 'mouseReleased'; x = $x; y = $y; button = 'right'; buttons = 0; clickCount = 1; modifiers = 0 } | Out-Null
        Write-Host "right2 $val"
      }
      'm:' {
        $xy = $val.Split(',')
        Click-At ([double]$xy[0]) ([double]$xy[1]) 2
        Write-Host "ctrl-click $val"
      }
      'x:' {
        # 跑一个外部 JS 文件（%X%/%Y% 会被替换成坐标）。
        # 目的：右键没法用 CDP 合成（headless 下右键盘事件根本不进页面），
        # 那就直接在页面里派发 PointerEvent，验证「掐掉内核菜单 + 应用自绘菜单」
        # 这两条链路本身通不通。
        $xy = $val.Split(',')
        $js = [System.IO.File]::ReadAllText($val.Split(',')[2], [System.Text.Encoding]::UTF8)
        $js = $js.Replace('%X%', $xy[0]).Replace('%Y%', $xy[1])
        Eval-Js $js
      }
      'k:' { Send-Key $val; Write-Host "key $val" }
      'e:' {
        # 跑一段 JS 并把结果打出来，用来确认事件到底有没有进页面。
        $sid = Send-Cdp 'Runtime.evaluate' @{ expression = $val; returnByValue = $true; awaitPromise = $true }
        $res = Receive-Until $sid -timeoutMs 20000
        if ($res -and $res.result.result) { Write-Host "eval => $($res.result.result.value)" }
        elseif ($res -and $res.result.exceptionDetails) { Write-Host "eval !! $($res.result.exceptionDetails.text)" }
        else { Write-Host 'eval => (no result)' }
      }
      't:' {
        Send-Cdp 'Input.insertText' @{ text = $val } | Out-Null
        Write-Host "text $val"
      }
      'w:' { Start-Sleep -Milliseconds ([int]$val) }
      'g:' {
        # 滚轮：CDP 的 mouseWheel 在 headless 下同样不进 Flutter，
        # 所以照抄右键的老办法——在页面里派发合成 WheelEvent。
        # 格式 g:x,y,deltaY,次数
        $p = $val.Split(',')
        $js = "var el=document.querySelector('flt-glass-pane')||document.body;for(var i=0;i<$($p[3]);i++){el.dispatchEvent(new WheelEvent('wheel',{deltaY:$($p[2]),deltaMode:0,clientX:$($p[0]),clientY:$($p[1]),bubbles:true,cancelable:true}))}1"
        Eval-Js $js
        Write-Host "wheel $val"
      }
      's:' {
        $p = [System.IO.Path]::ChangeExtension($Out, $null).TrimEnd('.')
        Save-Shot ("$p`_$val.png")
      }
    }
    Start-Sleep -Milliseconds 800
  }
  Start-Sleep -Seconds 3
}

if ($EvalAfter -ne '') { Eval-Js $EvalAfter }

$id = Send-Cdp 'Page.captureScreenshot' @{ format = 'png'; captureBeyondViewport = $false }
$shot = Receive-Until $id -timeoutMs 40000
if ($shot -and $shot.result.data) {
  [System.IO.File]::WriteAllBytes($Out, [System.Convert]::FromBase64String($shot.result.data))
  Write-Host "saved $Out"
} else {
  Write-Host 'screenshot failed'
}

Send-Cdp 'Browser.close' @{} | Out-Null
Start-Sleep -Seconds 2
try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}

