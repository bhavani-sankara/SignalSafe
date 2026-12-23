package org.signalsafe.field;

import android.app.*;
import android.content.*;
import android.os.*;
import android.graphics.*;
import android.view.*;
import android.widget.*;
import android.content.pm.PackageManager;
import java.io.*;
import java.util.*;
import java.text.SimpleDateFormat;
import static android.Manifest.permission.*;

public class Recorder extends Activity {
    private LinearLayout page;
    private TextView status, syncStatus;
    private Button record, save, delete, sync;
    private CheckBox consent;
    private String pending;
    private final Handler clock=new Handler(Looper.getMainLooper());
    private final Runnable render=new Runnable() {
        public void run(){
            boolean on=Drive.active;
            status.setText(Drive.status);
            record.setText(on?"Stop recording":"Start offline session");
            record.setEnabled(on||consent.isChecked());
            consent.setEnabled(!on);
            save.setEnabled(!on);
            delete.setEnabled(!on);
            sync.setEnabled(!on);
            boolean paired=Sync.enabled(Recorder.this);
            sync.setText(paired?"Turn off sync":"Pair with dashboard");
            syncStatus.setText(paired?"Auto-sync on · "+Sync.queued(Recorder.this).length+" pending\n"+
                Sync.prefs(Recorder.this).getString("status","Ready"):"Auto-sync off · Phone only");
            consent.setText(paired?"Record and sync this session":"Record this session on my phone");
            clock.postDelayed(this,500);
        }
    };
    private int dp(int n){return Math.round(n*getResources().getDisplayMetrics().density);}
    private TextView text(String s,int size,int color){
        TextView v=new TextView(this);
        v.setText(s); v.setTextSize(size); v.setTextColor(color);
        v.setPadding(0,dp(8),0,dp(8)); page.addView(v); return v;
    }
    private Button button(String s,View.OnClickListener action){
        Button b=new Button(this); b.setAllCaps(false); b.setText(s);
        b.setOnClickListener(action); page.addView(b); return b;
    }
    private void message(String msg){Toast.makeText(this,msg,Toast.LENGTH_LONG).show();}
    public void onCreate(Bundle saved){
        super.onCreate(saved);
        if(saved!=null) pending=saved.getString("pending");
        ScrollView scroll=new ScrollView(this);
        page=new LinearLayout(this); page.setOrientation(LinearLayout.VERTICAL);
        scroll.addView(page); setContentView(scroll);
        scroll.setOnApplyWindowInsetsListener((v,w)->{
            Insets i=w.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());
            page.setPadding(i.left+dp(24),i.top+dp(20),i.right+dp(24),i.bottom+dp(24)); return w;
        });
        text("SIGNALSAFE   /   FIELD",14,0xff00695c).setTypeface(Typeface.DEFAULT_BOLD);
        text("Measure a drive",30,0xff172e40).setTypeface(Typeface.DEFAULT_BOLD);
        text("Every ~5 seconds we save precise GPS, time, carrier codes, service, cellular connectivity and signal for your default data SIM. Logging continues with the screen off for up to 4 hours.",16,0xff33485a);
        text("Trips reveal your precise route. With sync on, completed trips upload encrypted. The phone deletes each recording after the server confirms it. Failed uploads stay here for retry.",15,0xff33485a);
        consent=new CheckBox(this); page.addView(consent);
        status=text("",17,0xff00695c);
        record=button("",v->{
            if(Drive.active){
                startService(new Intent(this,Drive.class).setAction("stop")); return;
            }
            if(!consent.isChecked())return;
            ArrayList<String> need=new ArrayList<>(Arrays.asList(ACCESS_COARSE_LOCATION,ACCESS_FINE_LOCATION,READ_PHONE_STATE));
            if(Build.VERSION.SDK_INT>=33)need.add(POST_NOTIFICATIONS);
            for(String p:need)if(checkSelfPermission(p)!=PackageManager.PERMISSION_GRANTED){
                requestPermissions(need.toArray(new String[0]),1);return;
            }
            begin();
        });
        record.setBackgroundColor(0xff00695c); record.setTextColor(Color.WHITE);
        syncStatus=text("",15,0xff00695c);
        sync=button("",v->configureSync());
        if(Sync.community(this))sync.setVisibility(View.GONE);
        text("Saved sessions",21,0xff172e40);
        save=button("Export a trip as CSV",v->choose(false));
        delete=button("Delete a trip",v->choose(true));
        text("Use the notification to stop. Manual CSV export is optional. Deleting a local trip does not remove uploaded copies.",14,0xff455c68);
        Sync.schedule(this);
    }
    private void configureSync(){
        consent.setChecked(false);
        if(Sync.enabled(this)){
            new AlertDialog.Builder(this).setTitle("Turn off auto-sync?")
                .setMessage("Pending trips stay on your phone and leave the queue. Already sent or in-flight copies may still reach your PC.")
                .setNegativeButton("Cancel",null).setPositiveButton("Turn off",(d,w)->Sync.disable(this)).show();
            return;
        }
        EditText code=new EditText(this);
        code.setHint("Dashboard pairing code");
        code.setInputType(android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_VARIATION_PASSWORD);
        code.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        new AlertDialog.Builder(this).setTitle("Pair this phone")
            .setMessage("Open Field measurements → Pair phone on your PC. Enter its code to send future completed trips over mobile data or Wi-Fi. Only pair with your own dashboard.")
            .setView(code).setNegativeButton("Cancel",null)
            .setPositiveButton("Enable sync",(d,w)->message(Sync.pair(this,code.getText().toString())?
                "Auto-sync enabled":"Check the pairing code")).show();
    }
    private void begin(){
        if(!consent.isChecked()||Drive.active)return;
        consent.setChecked(false);
        startForegroundService(new Intent(this,Drive.class));
    }
    public void onRequestPermissionsResult(int code,String[] names,int[] results){
        if(results.length==0)return;
        for(int r:results)if(r!=PackageManager.PERMISSION_GRANTED){
            message("Allow precise location, phone and notifications to record."); return;
        }
        begin();
    }
    protected void onResume(){super.onResume();render.run();}
    protected void onPause(){clock.removeCallbacks(render);super.onPause();}
    protected void onSaveInstanceState(Bundle b){b.putString("pending",pending);super.onSaveInstanceState(b);}
    private void choose(boolean remove){
        File[] files=Sync.folder(this).listFiles(f->f.getName().endsWith(".csv"));
        if(files==null||files.length==0){message("No saved trips");return;}
        Arrays.sort(files,(a,b)->Long.compare(b.lastModified(),a.lastModified()));
        String[] labels=new String[files.length];
        for(int j=0;j<files.length;j++)labels[j]=new SimpleDateFormat("dd MMM yyyy · HH:mm:ss",Locale.getDefault())
            .format(new Date(files[j].lastModified()))+" · "+files[j].length()+" B";
        new AlertDialog.Builder(this).setTitle(remove?"Delete which trip?":"Export precise locations").setItems(labels,(d,j)->{
            File f=files[j];
            if(remove)new AlertDialog.Builder(this).setMessage("Permanently delete this phone copy? Exported copies remain.")
                .setNegativeButton("Cancel",null).setPositiveButton("Delete",(x,y)->{
                    if(f.delete()){Sync.marker(f).delete();message("Deleted");}
                    else message("Could not delete");
                }).show();
            else {
                pending=f.getName();
                startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).setType("text/csv")
                    .addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_TITLE,"SignalSafe-"+pending),9);
            }
        }).show();
    }
    protected void onActivityResult(int code,int result,Intent data){
        if(code!=9||result!=RESULT_OK||pending==null||data==null)return;
        try(InputStream in=new FileInputStream(new File(Sync.folder(this),pending));
            OutputStream out=getContentResolver().openOutputStream(data.getData(),"wt")){
            byte[] buf=new byte[8192];int n;
            while((n=in.read(buf))!=-1)out.write(buf,0,n);
            out.flush();message("Exported");
        }catch(Exception e){message("Could not export");}
        pending=null;
    }
}
