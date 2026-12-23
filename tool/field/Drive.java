package org.signalsafe.field;

import android.app.*;
import android.content.*;
import android.location.*;
import android.net.*;
import android.os.*;
import android.provider.Settings;
import android.telephony.*;
import java.io.*;
import java.util.*;

public class Drive extends Service implements LocationListener {
    static boolean active;
    static volatile String openTrip;
    // Activity and service callbacks run on the main looper. A manual session
    // has no owner and must never be stopped by an old navigation callback.
    static String navigationToken;
    static String status = "Ready · Recording is off";
    private int sub, count;
    private TelephonyManager phone;
    private LocationManager gps;
    private String sim;
    private File file;
    private String sessionKey;
    private long started;
    private static final boolean EMULATED = Build.FINGERPRINT.startsWith("generic")
        || Build.PRODUCT.contains("sdk_gphone") || Build.MODEL.contains("Emulator")
        || Build.HARDWARE.equals("goldfish") || Build.HARDWARE.equals("ranchu");
    private final Handler timer = new Handler(Looper.getMainLooper());

    public IBinder onBind(Intent i) { return null; }

    public int onStartCommand(Intent i, int flags, int id) {
        if ("stop".equals(i.getAction())) { finish("Stopped"); return START_NOT_STICKY; }
        if (active) return START_NOT_STICKY;
        navigationToken=i.getStringExtra("navigationToken");
        try {
            NotificationManager nm = getSystemService(NotificationManager.class);
            nm.createNotificationChannel(new NotificationChannel("drive","Field logging",NotificationManager.IMPORTANCE_LOW));
            PendingIntent stop = PendingIntent.getService(this,0,new Intent(this,Drive.class).setAction("stop"),PendingIntent.FLAG_IMMUTABLE);
            startForeground(7,new Notification.Builder(this,"drive")
                .setSmallIcon(android.R.drawable.ic_menu_mylocation)
                .setContentTitle("SignalSafe · Recording GPS and signal")
                .setContentText((Sync.enabled(this)?"Encrypted sync after stopping":"Phone only")+" · 4 hour limit")
                .setContentIntent(PendingIntent.getActivity(this,0,new Intent(this,Recorder.class),PendingIntent.FLAG_IMMUTABLE))
                .setOngoing(true).addAction(new Notification.Action.Builder(null,"Stop",stop).build()).build());
            gps = getSystemService(LocationManager.class);
            sub = SubscriptionManager.getDefaultDataSubscriptionId();
            phone = getSystemService(TelephonyManager.class).createForSubscriptionId(sub);
            sim = phone.getSimOperator();
            if (sub < 0 || !sim.matches("[0-9]{5,6}") || phone.getSimState()!=TelephonyManager.SIM_STATE_READY)
                throw new IllegalStateException();
            sessionKey=Sync.seed(this);
            file = new File(Sync.folder(this),UUID.randomUUID()+".csv");
            openTrip=file.getName();
            append("session,ms,lat,lng,accuracy,sim,network,state,data,lte,nr,age,mock\n");
            started = SystemClock.elapsedRealtime();
            count=0;
            gps.requestLocationUpdates(LocationManager.GPS_PROVIDER,5000,0,this);
            active=true;
            status="Recording · Waiting for GPS outdoors";
            timer.postDelayed(()->finish("Four-hour limit"),14400000);
        } catch(Exception e) { finish("Check permissions, GPS, storage and default data SIM"); }
        return START_NOT_STICKY;
    }

    private void append(String s) throws IOException {
        try(FileOutputStream out = new FileOutputStream(file,true)) {
            out.write(s.getBytes("UTF-8"));
        }
    }

    private String dbm(int value) {
        return value>=-150 && value<=-30 ? Integer.toString(value) : "";
    }

    public void onLocationChanged(Location fix) {
        if (!active || !fix.hasAccuracy() || fix.getElapsedRealtimeMillis()<started ||
            SystemClock.elapsedRealtime()-fix.getElapsedRealtimeMillis()>10000) return;
        try {
            if (sub!=SubscriptionManager.getDefaultDataSubscriptionId() || !sim.equals(phone.getSimOperator())
                    || phone.getSimState()!=TelephonyManager.SIM_STATE_READY) {
                finish("Data SIM changed"); return;
            }
            ServiceState s=phone.getServiceState();
            String state="unknown", lte="", nr="", data="unknown";
            if (Settings.Global.getInt(getContentResolver(),Settings.Global.AIRPLANE_MODE_ON,0)==1 ||
                    !phone.isDataEnabled()) state="disabled";
            else if (s!=null) {
                switch(s.getState()) {
                    case ServiceState.STATE_IN_SERVICE: state="service"; break;
                    case ServiceState.STATE_OUT_OF_SERVICE: state="out"; break;
                    case ServiceState.STATE_EMERGENCY_ONLY: state="emergency"; break;
                }
            }
            ConnectivityManager cm=getSystemService(ConnectivityManager.class);
            NetworkCapabilities net=cm.getNetworkCapabilities(cm.getActiveNetwork());
            if(net!=null && net.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
                    && !net.hasTransport(NetworkCapabilities.TRANSPORT_VPN))
                data=net.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)?"validated":"unvalidated";
            String network=phone.getNetworkOperator();
            if(!network.matches("[0-9]{5,6}")) network="";
            SignalStrength signal=phone.getSignalStrength();
            long age=signal==null?-1:SystemClock.elapsedRealtime()-signal.getTimestampMillis();
            if ("service".equals(state) && age>=0 && age<=10000) {
                for(CellSignalStrengthLte v:signal.getCellSignalStrengths(CellSignalStrengthLte.class)) lte=dbm(v.getRsrp());
                for(CellSignalStrengthNr v:signal.getCellSignalStrengths(CellSignalStrengthNr.class)) nr=dbm(v.getSsRsrp());
            }
            append(String.format(Locale.US,"%s,%d,%.7f,%.7f,%.1f,%s,%s,%s,%s,%s,%s,%d,%d\n",
                file.getName().substring(0,36),fix.getTime(),fix.getLatitude(),fix.getLongitude(),
                fix.getAccuracy(),sim,network,state,data,lte,nr,age,fix.isMock()||EMULATED?1:0));
            if(count==0 && sessionKey.equals(Sync.seed(this)))Sync.enqueue(this,file);
            status="Recording · "+(++count)+" fixes · ±"+Math.round(fix.getAccuracy())+" m\n"+state+" · "+data+
                (lte.isEmpty()?"":" · LTE "+lte)+(nr.isEmpty()?"":" · NR "+nr);
        } catch(Exception e) { finish("Recording interrupted · check phone access and storage"); }
    }

    public void onProviderDisabled(String p) { finish("GPS disabled"); }
    public void onTaskRemoved(Intent root) {
        if(navigationToken!=null)finish("Navigation closed");
        super.onTaskRemoved(root);
    }
    private void finish(String message) {
        active=false;
        status=message+" · "+count+" fixes";
        stopSelf();
    }
    public void onDestroy() {
        active=false;
        timer.removeCallbacksAndMessages(null);
        if(gps!=null) gps.removeUpdates(this);
        openTrip=null;
        navigationToken=null;
        Sync.schedule(this);
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }
}
