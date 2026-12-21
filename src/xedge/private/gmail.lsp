<?lsp -- Preserve the redirect URI registered with Google.
response:setheader("Cache-Control","no-store")
response:setheader("Referrer-Policy","no-referrer")
if not xedge.mailCallback(request) then response:senderror(400) end
?>
