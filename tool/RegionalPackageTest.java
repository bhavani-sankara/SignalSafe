import com.signalsafe.signalsafe.*;
import java.nio.file.*;
import java.util.Base64;

class RegionalPackageTest {
    public static void main(String[] args) throws Exception {
        byte[] bytes=Files.readAllBytes(Path.of(args[0]));
        int id=Integer.parseInt(args[1]);
        byte[] key=Base64.getDecoder().decode(HistoryPackage.KEY);
        RegionalPackage pack=new RegionalPackage(bytes,id,key);
        System.out.println("Verified "+id+" version "+pack.version+" entries "+(pack.raw.length-4)/16);
        try { new RegionalPackage(bytes,id+1,key);throw new AssertionError(); }
        catch(java.io.IOException expected) {}
        bytes[20]^=1;
        try { new RegionalPackage(bytes,id,key);throw new AssertionError(); }
        catch(SecurityException expected) {}
    }
}
