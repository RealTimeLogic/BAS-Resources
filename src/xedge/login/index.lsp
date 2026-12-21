<?lsp
local hasUserDb,sso,testSso=xedge.hasUserDb()
response:setheader("Cache-Control","no-store")
response:setheader("Referrer-Policy","no-referrer")
local function esc(s)
   return (s:gsub("&","&amp;"):gsub("<","&lt;"):gsub(">","&gt;"))
end

local function doIdErr(secretErr,recovery)
?>
<div class="center">
   <div class="alert"><p>Login failed: <?lsp=esc(secretErr)?></p></div>
   <form method="post" class="form" style="width:100%;" autocomplete="off">
     <input name="recovery" type="hidden" value="<?lsp=recovery?>" />
     <?lsp if hasUserDb then ?>
     <div class="frow"><input name="operator" required placeholder="Local administrator"/></div>
     <div class="frow"><input name="password" type="password" required placeholder="Local password"/></div>
     <?lsp end ?>
     <div class="frow">
      <input name="secret" type="password" maxlength="512" required placeholder="Enter new client secret value" />
     </div>
     <?lsp if not sso.label then ?>
     <div class="frow">
      <input name="expires" type="date" required />
     </div>
     <?lsp end ?>
     <div class="frow"><input type="submit" value="Test and activate secret"/></div>
   </form>
</div>
<?lsp
end

local function emitLogin(err,ssoErrCodes,recovery,status)
   if ssoErrCodes then
      local errors={
         [7000215]="Invalid client secret",
         [7000222]="The client secret has expired",
         [700025]="Register the Entra redirect URI under the Web platform"
      }
      for _,code in ipairs(ssoErrCodes) do
         if errors[code] then err=errors[code] break end
      end
   end
   if recovery then return doIdErr(err,recovery) end
?>
<div class="center">
  <?lsp if err then ?>
   <div class="<?lsp=status == "starting" and "login-status" or "alert"?>"><p><?lsp=status == "starting" and "" or "Login failed: "?><?lsp=esc(err)?></p></div>
  <?lsp end if hasUserDb then ?>
   <form method="post" class="form" style="width:100%;">
     <input type="hidden" name="locallogin"/>
     <div class="frow">
      <input name="username" type="text" placeholder="Enter your username" />
     </div>
     <div class="frow">
      <input id="password" name="password" type="password" placeholder="Enter your password"/>
     </div>
     <div class="frow"><input type="submit" value="Sign in"/></div>
   </form>
  <?lsp
  end
  if hasUserDb and sso then response:write'<div class="or">- OR -</div>' end
  if sso then
  ?>
<button id="sso" type="submit">
   <div class="frow">
<?lsp if sso.label then ?>
<span>Sign in with <?lsp=esc(sso.label)?></span>
<?lsp else ?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 23 23"><path fill="#252526" d="M0 0h23v23H0z"/><path fill="#f35325" d="M1 1h10v10H1z"/><path fill="#81bc06" d="M12 1h10v10H12z"/><path fill="#05a6f0" d="M1 12h10v10H1z"/><path fill="#ffba08" d="M12 12h10v10H12z"/></svg>
<span>Sign in with Microsoft</span>
<?lsp end ?>
   </div>
</button>
  <?lsp end ?>
</div>
<?lsp
end

local function emitOK()
   response:write'<script>authenticated();</script>'
end

local data=request:data()
if request:method()=="GET" then
   local callback=data.code or data.error
   local test=testSso and (callback or data.test) and testSso(request,not callback)
   if test=="redirect" then return end
   if test=="starting" then
      response:write'<meta http-equiv="refresh" content="2"><p>Connecting to the provider...</p>'
      return
   end
   if test=="done" then response:sendredirect"/rtl/login/?tested=1" return end
   if data.tested or data.test and not callback then
      response:write'<p>Return to Authentication settings.</p><script>window.close()</script>'
      return
   end
end
if not xedge.authenticator then return emitOK() end

local function password(name)
   if name and data.password then
      local hash,max,recycle=xedge.authuser:getpwd(name)
      if hash and hash==xedge.ha1(name,data.password) then return true,max,recycle end
   end
end

local function login(name,max,recycle)
   if request:login(name,max,recycle)~=true then return "Too many authenticated users" end
   request:session().xadmin=true
end

local session=request:session()
local ok,err,codes,recovery,status
if request:method()=="POST" then
   if data.recovery and sso and sso.rotate then
      if hasUserDb and not password(data.operator) then response:senderror(403) return end
      ok,err,recovery,status=sso.rotate(request,data.secret,data.expires,data.recovery)
      if ok then return end
   elseif hasUserDb and data.locallogin then
      local valid,max,recycle=password(data.username)
      if valid then
         err=login(data.username,max,recycle)
         ok=not err
      else err="Invalid credentials" end
   end
elseif sso and (data.code or data.error) then
   local header,payload
   header,payload,codes,recovery=sso.login(request)
   if header then
      local name=sso.account or (not sso.label and payload.tid..":"..payload.oid)
      err=login(name or "oidc:"..ba.b64urlencode(ba.crypto.hash"sha256"(payload.iss)("\0")(payload.sub)(true)),2,false)
   else err=payload end
   if err then request:session(true).ssoResult={err,codes,recovery} end
   response:sendredirect"/rtl/login/"
   return
elseif session and session.ssoResult then
   local result=session.ssoResult
   session.ssoResult=nil
   err,codes,recovery=result[1],result[2],result[3]
elseif request:user() then
   ok=session and session.xadmin
elseif data.sso and sso then
   ok,err,codes,status=sso.sendredirect(request)
   if ok then return end
elseif not hasUserDb and not sso then
   err="SSO is unavailable. Contact the administrator."
end
?>
<!DOCTYPE html>
<html lang="en">
<head>
  <title>Xedge</title>
  <meta charset="UTF-8"/>
  <meta name="viewport" content="width=device-width, initial-scale=1.0"/>
  <link rel="stylesheet" href="../assets/xedge.css"/>
<style>
.login-frame h2 {font: normal bold 20px/30px sans-serif; text-align: center; padding: 10px; color: #FFF; }
.center {display: flex;justify-content: center;align-items: center;flex-direction:column-reverse;height: calc(100vh - 30px - 20px);grid-gap:10px;}
#sso {max-width:90%;overflow-wrap:anywhere;padding:10px 12px;box-shadow: 0px 0px 7px;background: #000;color:#fff;font-size: 15px;line-height: 23px;}
#sso:hover {background: #2F2F2F;}
#sso .frow{gap: 12px; margin: 0;}
#sso svg {max-height:20px}
.login-status {color:var(--yellow);text-align:center;padding:10px;max-width:460px;}
</style>
<script>
function authenticated() {
  if(window.opener) {
    if(window.opener.authenticated) {
      try {window.opener.authenticated();}
      catch(e) {}
    }
    window.close();
  }
  else if(window.top && window.top.login)
    window.top.login();
  else
    location.href="../";
};
addEventListener("DOMContentLoaded",()=>{
  let w,b=document.getElementById("sso");
  if(!b) return;
  b.addEventListener("click",()=>{
    if(w) return;
    w=window.open("./?sso=","XedgeSignIn","popup,width=500,height=600,left="+
      (screen.width-500)/2+",top="+(screen.height-600)/2);
    if(!w) return;
    let i = setInterval(function() {
      if(w.closed) {
	clearInterval(i);
	w=null;
	window.top.location.reload();
      }
    },1000);
  });
});
</script>
</head>
<body class="login-frame">
<h2>Login</h2>
<?lsp if ok then emitOK() else emitLogin(err,codes,recovery,status) end ?>
</body>
</html>
