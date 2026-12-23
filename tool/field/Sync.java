package org.signalsafe.field;

import android.app.job.*;
import android.content.*;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.security.*;
import javax.crypto.*;
import javax.crypto.spec.*;
import org.json.JSONObject;
import static java.nio.charset.StandardCharsets.UTF_8;

public class Sync extends JobService {
    private static final int JOB=405;
    private static final String ENDPOINT="https://kpuzcbwuhvngebbixgbc.supabase.co/functions/v1/field-sync";
    private volatile HttpURLConnection connection;
    private volatile JobParameters running;

    static SharedPreferences prefs(Context c){return c.getSharedPreferences("sync",MODE_PRIVATE);}
    static boolean community(Context c){return "com.signalsafe.signalsafe".equals(c.getPackageName());}
    static String account(Context c){return prefs(c).getString("account","");}
    static String seed(Context c){
        if(!community(c))return prefs(c).getString("key","");
        return account(c).isEmpty()?"":prefs(c).getString("contribution-v1","");
    }
    static File folder(Context c){
        if(!community(c))return c.getNoBackupFilesDir();
        String id=account(c);
        File dir=new File(c.getNoBackupFilesDir(),id.isEmpty()?"guest":"user-"+id);
        dir.mkdirs();
        return dir;
    }
    static void stopSharing(Context c){
        prefs(c).edit().remove("key").remove("contribution-v1").remove("status").commit();
        c.getSystemService(JobScheduler.class).cancel(JOB);
        for(File marker:queued(c))marker.delete();
    }
    private static final String PUBLIC_KEY="MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAxOeW6ZA9gvG9M/Ena5o6oo1kB5bZQtOsXfnqnAZCnC+BWsVU6gADogQaaIV0sbERAa20bGlxVmld4CFO+GTPpIbT3dYPPBgJYex4hi4xP+di4eKAJKn53c8DXyfgqwPlk5sETTMBsKVGTwV3Br/4mdVeM4uABjajoTeGJaDHuzwK+Kad2yJcVOkAJYwZy76D37hyPRwwteW/p10NmC8x/pIaAwqbohuElCVrqT9lg1uus/Acmjph2bptKSpeyMqKxaRLmn1JXJWazNN1r0635OpOFQ1tgZ/oV7MfDbXnT8LHGPT94TtaoMDot5xwEkpC4ijFhAxsAQmu/V0J3NMEX6OVkMfgE25D5UnCvgTy2tzDmJ0/aX9uIliyNaRHk0QUT47XWzIcZLsl3TjcnILb98f+0Ropfz51eMgBXoHLH7+i5Ts6qhJ5Hp+6Fnoz91av8UfjXWHH9HsVqPGD8C0tcKxt4iYp0PnaQErAsTVDzYw3U/viJWj5y7/NTGEbAhhFAgMBAAE=";
    static byte[] envelope(String trip,byte[] raw)throws Exception{
        byte[] aes=new byte[32];new SecureRandom().nextBytes(aes);
        PublicKey pub=KeyFactory.getInstance("RSA").generatePublic(
            new java.security.spec.X509EncodedKeySpec(android.util.Base64.decode(PUBLIC_KEY,android.util.Base64.DEFAULT)));
        Cipher wrap=Cipher.getInstance("RSA/ECB/OAEPPadding");
        wrap.init(Cipher.ENCRYPT_MODE,pub,new OAEPParameterSpec("SHA-256","MGF1",
            java.security.spec.MGF1ParameterSpec.SHA256,PSource.PSpecified.DEFAULT));
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,new SecretKeySpec(aes,"AES"));
        cipher.updateAAD(trip.getBytes(UTF_8));
        if(cipher.getIV().length!=12)throw new IOException();
        ByteArrayOutputStream out=new ByteArrayOutputStream();
        out.write(wrap.doFinal(aes));out.write(cipher.getIV());out.write(cipher.doFinal(raw));
        return android.util.Base64.encode(out.toByteArray(),android.util.Base64.NO_WRAP);
    }
    static boolean enabled(Context c){return !seed(c).isEmpty();}
    static byte[] hash(byte[] data) throws GeneralSecurityException {
        return MessageDigest.getInstance("SHA-256").digest(data);
    }
    static String hex(byte[] data){
        StringBuilder out=new StringBuilder();
        for(byte b:data)out.append(Character.forDigit((b&255)>>4,16)).append(Character.forDigit(b&15,16));
        return out.toString();
    }
    static String derive(String tag,String key) throws GeneralSecurityException {
        return hex(hash((tag+":"+key).getBytes(UTF_8)));
    }
    static boolean pair(Context c,String code){
        String clean=code.replaceAll("[\\s-]","").toLowerCase(java.util.Locale.ROOT);
        if(!clean.matches("[0-9a-f]{36}"))return false;
        String key=clean.substring(0,32);
        try {
            if(!clean.endsWith(derive("check",key).substring(0,4)))return false;
            return prefs(c).edit().putString("key",key).putString("status","Ready for new trips").commit();
        }catch(Exception e){return false;}
    }
    static File marker(File csv){return new File(csv+".queue");}
    static File[] queued(Context c){
        File[] list=folder(c).listFiles(f->f.getName().endsWith(".csv.queue"));
        return list==null?new File[0]:list;
    }
    static void disable(Context c){
        prefs(c).edit().clear().commit();
        c.getSystemService(JobScheduler.class).cancel(JOB);
        for(File f:queued(c))f.delete();
    }
    static void schedule(Context c){
        if(!enabled(c)||queued(c).length==0)return;
        JobInfo job=new JobInfo.Builder(JOB,new ComponentName(c,Sync.class))
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setPersisted(true)
            .setBackoffCriteria(60000,JobInfo.BACKOFF_POLICY_EXPONENTIAL).build();
        if(c.getSystemService(JobScheduler.class).schedule(job)!=JobScheduler.RESULT_SUCCESS)
            prefs(c).edit().putString("status","Reopen to retry").apply();
    }
    static void enqueue(Context c,File csv) throws IOException {
        if(!enabled(c))return;
        // A queued file never changes owner if the phone is paired again.
        try {
            Files.write(marker(csv).toPath(),derive("owner",seed(c)).getBytes(UTF_8));
            schedule(c);
        }catch(GeneralSecurityException e){throw new IOException(e);}
    }
    static byte[] seal(String key,byte[] plain) throws Exception {
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,new SecretKeySpec(hash(("seal:"+key).getBytes(UTF_8)),"AES"));
        ByteArrayOutputStream output=new ByteArrayOutputStream();
        byte[] nonce=cipher.getIV();
        if(nonce.length!=12)throw new IOException();
        output.write(nonce);
        output.write(cipher.doFinal(plain));
        return output.toByteArray();
    }
    private void upload(JobParameters p,File marker,String key) throws Exception {
        File csv=new File(marker.getPath().replaceFirst("[.]queue$",""));
        if(!csv.isFile()){marker.delete();return;}
        if(csv.getName().equals(Drive.openTrip))return;
        String owner=derive("owner",key);
        String queuedAs=new String(Files.readAllBytes(marker.toPath()),UTF_8);
        if(!owner.equals(queuedAs) && !queuedAs.startsWith(owner+"\n"))return;
        if(csv.length()>4194304)throw new IOException();
        boolean shared=community(this);
        String trip=csv.getName().substring(0,36);
        byte[] raw=Files.readAllBytes(csv.toPath());
        if(TripCleanup.resume(csv,marker,owner,raw))return;
        byte[] body=shared?envelope(trip,raw):seal(key,raw);
        String id=shared?trip:hex(hash(body));
        URL url=new URL(shared?ENDPOINT.replace("field-sync","community-drive")+"?op=put&trip="+id:
            ENDPOINT+"?op=put&id="+id);
        HttpURLConnection h=(HttpURLConnection)p.getNetwork().openConnection(url);
        connection=h;
        try{
            h.setInstanceFollowRedirects(false);
            h.setConnectTimeout(15000);h.setReadTimeout(30000);
            h.setRequestMethod("POST");h.setDoOutput(true);
            h.setRequestProperty("Content-Type","application/octet-stream");
            h.setRequestProperty("X-Field-Key",shared?key:derive("send",key));
            h.setFixedLengthStreamingMode(body.length);
            if(running!=p||!key.equals(seed(this))||!marker.exists())return;
            try(OutputStream out=h.getOutputStream()){out.write(body);}
            int code=h.getResponseCode();
            if(shared && code==403){
                getMainExecutor().execute(()->{
                    if(key.equals(seed(this)))stopSharing(this);
                });
                return;
            }
            if(code!=200)throw new IOException();
            String receipt;
            try(BufferedReader r=new BufferedReader(new InputStreamReader(h.getInputStream(),UTF_8))){
                receipt=new JSONObject(r.readLine()).getString(shared?"trip":"id");
            }
            if(running!=p||!key.equals(seed(this))||csv.getName().equals(Drive.openTrip))return;
            TripCleanup.confirm(csv,marker,owner,raw,id,receipt);
        } finally {h.disconnect();connection=null;}
    }
    public boolean onStartJob(JobParameters p){
        running=p;
        String key=seed(this);
        if(key.isEmpty())return false;
        new Thread(()->{
            boolean failed=false;
            for(File f:queued(this)){
                if(running!=p) return;
                try{upload(p,f,key);}catch(Exception e){failed=true;}
            }
            if(running==p&&key.equals(seed(this))){
                boolean retry=queued(this).length>0;
                prefs(this).edit().putString("status",failed?"Upload pending · retrying":
                    retry?"Waiting for trip to finish":"Uploaded to encrypted queue").apply();
                jobFinished(p,retry);
            }
        }).start();
        return true;
    }
    public boolean onStopJob(JobParameters p){
        if(running==p){
            running=null;
            HttpURLConnection h=connection;
            if(h!=null)new Thread(h::disconnect).start();
        }
        return enabled(this);
    }
}

/** A verified receipt changes the queued task from uploading to local cleanup. */
final class TripCleanup {
    private static String receipt(String owner,byte[] raw) throws GeneralSecurityException {
        byte[] hash=MessageDigest.getInstance("SHA-256").digest(raw);
        return owner+"\n"+java.util.Base64.getEncoder().encodeToString(hash);
    }
    static boolean resume(File csv,File marker,String owner,byte[] raw) throws Exception {
        String state=new String(Files.readAllBytes(marker.toPath()),UTF_8);
        if(owner.equals(state))return false;
        if(!receipt(owner,raw).equals(state))throw new IOException("Recording or owner changed");
        if(!csv.getName().matches("[0-9a-f-]{36}[.]csv") || !marker.equals(new File(csv+".queue")))
            throw new IOException("Invalid trip path");
        if(!MessageDigest.isEqual(raw,Files.readAllBytes(csv.toPath())))
            throw new IOException("Recording changed");
        Files.delete(csv.toPath());
        Files.deleteIfExists(marker.toPath());
        return true;
    }
    static void confirm(File csv,File marker,String owner,byte[] raw,String expected,String received)
            throws Exception {
        if(!expected.equals(received))throw new IOException("Unexpected upload receipt");
        if(!owner.equals(new String(Files.readAllBytes(marker.toPath()),UTF_8)))
            throw new IOException("Queue changed");
        Path tmp=Files.createTempFile(marker.getParentFile().toPath(),"receipt-", ".tmp");
        try {
            Files.write(tmp,receipt(owner,raw).getBytes(UTF_8));
            Files.move(tmp,marker.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(tmp);
        }
        resume(csv,marker,owner,raw);
    }
}
