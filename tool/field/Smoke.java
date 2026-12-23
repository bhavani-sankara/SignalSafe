package org.signalsafe.field;

import android.app.*;
import android.content.*;
import android.os.*;
import java.io.*;

/** Instrumentation compiled only into the disposable emulator test package. */
public class Smoke extends Instrumentation {
    public void onCreate(Bundle args){start();}
    public void onStart(){
        Context c=getTargetContext();
        Bundle result=new Bundle();
        try{
            startActivitySync(new Intent(c,Recorder.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            String key="0123456789abcdef0123456789abcdef";
            if(Sync.enabled(c)||!Sync.pair(c,key+Sync.derive("check",key).substring(0,4)))throw new AssertionError();
            result.putString("cipher",Sync.hex(Sync.seal(Sync.seed(c),new byte[]{1,2,3})));
            Sync.disable(c);
            Intent intent=new Intent(c,Drive.class);
            c.startForegroundService(intent);
            Thread.sleep(18000);
            runOnMainSync(()->result.putString("recording",Drive.status));
            c.stopService(intent);
            waitForIdleSync();
            long latest=0;
            for(File f:c.getNoBackupFilesDir().listFiles()){
                if(f.lastModified()<=latest)continue;
                latest=f.lastModified();
                try(BufferedReader reader=new BufferedReader(new FileReader(f))){
                    result.putString("header",reader.readLine());
                    result.putString("first",reader.readLine());
                }
            }
            result.putString("stopped",Boolean.toString(!Drive.active));
        }catch(Exception e){result.putString("error",e.toString());}
        finish(Activity.RESULT_OK,result);
    }
}
