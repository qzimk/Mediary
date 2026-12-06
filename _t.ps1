$ct='text/html'; $bytes=@(1,2,3); $cache='no-cache'
$head = "HTTP/1.1 200 OK`r`nContent-Type: $ct`r`nContent-Length: $($bytes.Length)`r`nCache-Control: $cache`r`nConnection: close`r`n`r`n"
$head.Length
