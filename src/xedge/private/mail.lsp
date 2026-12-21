<?lsp
response:setheader("Cache-Control","no-store")
response:setheader("Referrer-Policy","no-referrer")
if xedge.mailCallback(request) then return end
if not request:data().done then response:senderror(400) return end
?>
<!doctype html>
<meta charset="utf-8">
<title>Xedge email setup</title>
<p>Return to Email settings in Xedge. You can close this window.</p>
<script>window.close()</script>
