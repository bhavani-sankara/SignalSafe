package com.signalsafe.signalsafe;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.security.KeyFactory;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;
import java.util.zip.GZIPInputStream;

/** RGN1 metadata and compressed bytes are authenticated before inflation. */
public final class RegionalPackage {
    public final long version;
    public final byte[] raw;
    public RegionalPackage(byte[] bytes, int id, byte[] key) throws Exception {
        int end = bytes.length - 384;
        if (end <= 16 || bytes.length > 4000000) throw new IOException("Length");
        Signature check = Signature.getInstance("SHA256withRSA");
        check.initVerify(KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(key)));
        check.update(bytes,0,end);
        if (!check.verify(bytes,end,384)) throw new SecurityException();
        ByteBuffer header = ByteBuffer.wrap(bytes);
        version = header.getLong();
        if (version<=0 || header.getInt()!=0x52474e31 || header.getInt()!=id)
            throw new IOException("Region");
        try (GZIPInputStream in = new GZIPInputStream(new ByteArrayInputStream(bytes,16,end-16))) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[16384];
            for (int n; (n=in.read(buf))!=-1;) {
                if (out.size()+n>16000000) throw new IOException("Inflated length");
                out.write(buf,0,n);
            }
            raw = out.toByteArray();
        }
        ByteBuffer b = ByteBuffer.wrap(raw);
        if (raw.length<20 || (raw.length-4)%16!=0 || b.getInt()!=0x49445431)
            throw new IOException("Format");
        b.order(ByteOrder.LITTLE_ENDIAN);
        long prev = -1;
        while (b.hasRemaining()) {
            long k = Integer.toUnsignedLong(b.getInt()), g=k/8;
            int dbm=b.getShort(), count=b.getInt();
            int first=b.getShort()&65535, last=b.getShort()&65535, days=b.getShort()&65535;
            boolean valid = count==0 ? first>=80 && first<=100 && last==0 && days==0
                    : days>0 && days<=count && days<=last-first+1;
            if (k<=prev || g/16000/888*100+(g%16000+28000)/848!=id ||
                    dbm< -1500 || dbm> -300 || !valid) throw new IOException("Record");
            prev=k;
        }
    }
}
