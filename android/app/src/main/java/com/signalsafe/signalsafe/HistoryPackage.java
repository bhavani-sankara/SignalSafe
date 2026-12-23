package com.signalsafe.signalsafe;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.security.KeyFactory;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;

public final class HistoryPackage {
    public static final int MAX = 32 * 1024 * 1024;
    public static final String KEY = "MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAvHJsdckvNZs1pWbZEgSPnOSNQtCD0unxyabMbmEWPQkJI7sJ1s+YYLarlXZwzGszH/i44fa4AB51oN9TCcTW1JoJ3XlGsZMd2zj91LS8vXKTuwQh8XMIClW+BEd4dsuf6f6xBmlKyknuyZeydLErshtbX444Qzh8MsYKkc2odJXnU2spKVEr9VxQaUnNiPYUeRGUOrMvEcoAruazx2YRcVtwlcru1akng/42BmT93C/4rsm5CxYBVII6S7CrZG4OzjUP2ZxsuWHavjXY+uGlcU+fVsmu+qNTxHIixWFj56aG9J4gTv66adRMZB6zji6BznJIPFHdmsi769D/ZIvsfJj9G7Co6sfZB0rk3iBFbyyJm6HKgzBJL71tf5To/du37YPgFCupkiBPLVE3gfw8QcLA7dkQEO3aqDsB11AkWkKUByXch8n71xBrr4nBFoLVJwixopGkgUCTYA2k+obdqQ+gndW1PaoUJJ3tDWFtBWGFLF687sD7rGyM4Tjrl9cPAgMBAAE=";

    public static long verify(byte[] bytes, byte[] publicKey) throws Exception {
        int end = bytes.length - 384;
        if (bytes.length > MAX || end < 28 || (end-12)%16 != 0) throw new IllegalArgumentException();
        Signature check = Signature.getInstance("SHA256withRSA");
        check.initVerify(KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(publicKey)));
        check.update(bytes, 0, end);
        if (!check.verify(bytes, end, 384)) throw new SecurityException();
        ByteBuffer b = ByteBuffer.wrap(bytes);
        long version = b.getLong();
        if (version <= 0 || b.getInt() != 0x49445431) throw new IllegalArgumentException();
        b.order(ByteOrder.LITTLE_ENDIAN);
        long prev = -1;
        while (b.position() < end) {
            long key = Integer.toUnsignedLong(b.getInt());
            int dbm = b.getShort();
            long n = Integer.toUnsignedLong(b.getInt());
            int first = b.getShort() & 65535, last = b.getShort() & 65535, days = b.getShort() & 65535;
            if (key <= prev || dbm < -1500 || dbm > -300 || days < 1 || days > n ||
                    days > last-first+1) throw new IllegalArgumentException();
            prev = key;
        }
        return version;
    }
}
