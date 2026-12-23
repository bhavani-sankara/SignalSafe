import com.signalsafe.signalsafe.HistoryPackage;
import java.nio.file.*;
import java.util.*;

public class HistoryPackageTest {
    public static void main(String[] args) throws Exception {
        byte[] input = Files.readAllBytes(Path.of(args[0]));
        byte[] key = Base64.getDecoder().decode(HistoryPackage.KEY);
        long version = HistoryPackage.verify(input, key);
        for (int i : new int[]{0, 8, 128, input.length-1}) {
            input[i] ^= 1;
            try {
                HistoryPackage.verify(input, key);
                throw new AssertionError("Accepted tampering at " + i);
            } catch (SecurityException expected) {}
            input[i] ^= 1;
        }
        try {
            HistoryPackage.verify(Arrays.copyOf(input,input.length-1), key);
            throw new AssertionError("Accepted partial package");
        } catch (IllegalArgumentException expected) {}
        System.out.println("Verified " + version + ", rejected modified and truncated packages");
    }
}
