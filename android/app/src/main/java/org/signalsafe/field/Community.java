package org.signalsafe.field;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;

import java.io.File;
import java.io.IOException;
import java.util.Map;
import java.util.HashMap;

import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Only live navigation may start a trip automatically. Manual trips have separate ownership. */
public final class Community implements MethodChannel.MethodCallHandler {
    private static final int REQUEST = 0x5358;
    private final Activity host;
    private MethodChannel.Result pending;
    private String pendingOwner;
    private String candidate, candidateAccount;

    private void switchAccount(String next) throws IOException {
        if (next==null || (!next.isEmpty() && !next.matches("[a-f0-9-]{36}"))) throw new IOException();
        if (next.equals(Sync.account(host))) return;
        candidate=null;
        stopNavigation();
        if (Drive.active) host.stopService(new Intent(host,Drive.class));
        Sync.stopSharing(host);
        if (optIn().exists() && !optIn().delete()) throw new IOException();
        if (!Sync.prefs(host).edit().putString("account",next).commit()) throw new IOException();
        if (optIn().exists() && !optIn().delete()) throw new IOException();
    }

    private String digest(String token) throws Exception {
        return token.isEmpty()?"":Sync.hex(Sync.hash(token.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
    }

    public Community(Activity host) { this.host = host; }

    private File optIn() { return new File(Sync.folder(host),"navigation-consent-v2"); }

    private String[] permissions() {
        return Build.VERSION.SDK_INT >= 33
            ? new String[]{Manifest.permission.ACCESS_COARSE_LOCATION,Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.POST_NOTIFICATIONS,Manifest.permission.READ_PHONE_STATE}
            : new String[]{Manifest.permission.ACCESS_COARSE_LOCATION,Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.READ_PHONE_STATE};
    }

    private boolean allowed() {
        for (String p:permissions()) if (host.checkSelfPermission(p)!=PackageManager.PERMISSION_GRANTED) return false;
        return true;
    }

    private void enable(MethodChannel.Result result) {
        try {
            if (!allowed()) {
                result.error("permissions","Allow precise location, phone and notifications to record drives.",null);
            } else {
                optIn().createNewFile();
                result.success(true);
            }
        } catch (IOException e) { result.error("storage","Could not save your choice.",null); }
    }

    public void permissionsResult(int request) {
        if (request==REQUEST && pending!=null) {
            MethodChannel.Result result=pending;
            pending=null;
            if (Sync.account(host).equals(pendingOwner)) enable(result);
            else result.error("account","Account changed. Please try again.",null);
        }
    }

    public void stopNavigation() {
        if (Drive.navigationToken!=null) {
            host.stopService(new Intent(host,Drive.class));
            Drive.navigationToken=null;
        }
    }

    private void beginNavigation(String token) {
        if (token==null || !optIn().exists() || !allowed() || Drive.active || Drive.navigationToken!=null) return;
        host.startForegroundService(new Intent(host,Drive.class).putExtra("navigationToken",token));
        Drive.navigationToken=token;
    }

    @Override public void onMethodCall(MethodCall call,MethodChannel.Result result) {
        if (Build.VERSION.SDK_INT<31) {
            result.error("unsupported","Coverage recording requires Android 12 or later.",null);
            return;
        }
        try {
            switch (call.method) {
                case "identity":
                    switchAccount((String)call.arguments);
                    break;
                case "prepareSharing":
                    if (Drive.active || Sync.enabled(host) || Sync.account(host).isEmpty() ||
                        !Sync.account(host).equals(call.arguments)) throw new IOException();
                    byte[] token=new byte[32];
                    new java.security.SecureRandom().nextBytes(token);
                    candidate=Sync.hex(token);
                    candidateAccount=Sync.account(host);
                    result.success(digest(candidate));
                    return;
                case "activateSharing":
                    if (Drive.active || candidate==null || !candidateAccount.equals(Sync.account(host)) ||
                        !digest(candidate).equals(call.arguments)) throw new IOException();
                    if (!Sync.prefs(host).edit().putString("contribution-v1",candidate)
                            .putString("status","Ready for new trips").commit()) throw new IOException();
                    candidate=null;
                    break;
                case "stopSharing":
                    if (!Sync.account(host).equals(call.arguments)) throw new IOException();
                    candidate=null;
                    Sync.stopSharing(host);
                    break;
                case "status":
                    Map<String,Object> info=new HashMap<>();
                    info.put("automatic",optIn().exists());
                    info.put("permitted",allowed());
                    info.put("paired",Sync.enabled(host));
                    info.put("device",digest(Sync.seed(host)));
                    info.put("queued",Sync.queued(host).length);
                    info.put("recording",Drive.active);
                    info.put("status",Sync.prefs(host).getString("status",""));
                    result.success(info);
                    return;
                case "recorder":
                    host.startActivity(new Intent(host,Recorder.class));
                    break;
                case "enable":
                    if (pending!=null) {result.error("busy","Finish the permission request first.",null);return;}
                    if (allowed()) enable(result);
                    else {pendingOwner=Sync.account(host);pending=result;host.requestPermissions(permissions(),REQUEST);}
                    return;
                case "disable":
                    stopNavigation();
                    if (optIn().exists() && !optIn().delete()) throw new IOException();
                    break;
                case "begin":
                    beginNavigation((String)call.arguments);
                    break;
                case "finish":
                    if (Drive.navigationToken!=null && Drive.navigationToken.equals(call.arguments)) stopNavigation();
                    break;
                default: result.notImplemented();return;
            }
            result.success(null);
        } catch (Exception e) {
            pending=null;
            result.error("field","Coverage recording unavailable. Check permissions and storage.",null);
        }
    }
}
