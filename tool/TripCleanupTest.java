package org.signalsafe.field;

import java.io.*;
import java.nio.file.*;
import java.util.UUID;
import static java.nio.charset.StandardCharsets.UTF_8;

public class TripCleanupTest {
    interface Action { void run() throws Exception; }
    static void rejected(Action action) throws Exception {
        try { action.run(); } catch (IOException expected) { return; }
        throw new AssertionError("Expected cleanup to be rejected");
    }
    static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }
    public static void main(String[] args) throws Exception {
        Path dir = Files.createTempDirectory("trip-cleanup");
        String trip = UUID.randomUUID().toString();
        File csv = dir.resolve(trip + ".csv").toFile();
        File marker = new File(csv + ".queue");
        byte[] raw = "sample".getBytes(UTF_8);
        String[] keep = {"history-v1.bin", "history-region-839.bin", UUID.randomUUID()+".csv"};
        try {
            for (String name : keep) Files.writeString(dir.resolve(name), "keep");
            Files.write(csv.toPath(), raw);
            Files.writeString(marker.toPath(), "owner");
            check(!TripCleanup.resume(csv, marker, "owner", raw));
            rejected(() -> TripCleanup.confirm(csv, marker, "owner", raw, trip, "wrong"));
            rejected(() -> TripCleanup.confirm(csv, marker, "other", raw, trip, trip));
            check(Files.readString(marker.toPath()).equals("owner"));
            check(Files.readString(csv.toPath()).equals("sample"));
            TripCleanup.confirm(csv, marker, "owner", raw, trip, trip);
            check(!csv.exists() && !marker.exists());

            // A recording that changed during upload must survive even with a valid receipt.
            Files.writeString(csv.toPath(), "changed");
            Files.writeString(marker.toPath(), "owner");
            rejected(() -> TripCleanup.confirm(csv, marker, "owner", raw, trip, trip));
            rejected(() -> TripCleanup.resume(csv, marker, "owner", Files.readAllBytes(csv.toPath())));
            check(Files.readString(csv.toPath()).equals("changed"));
            Files.write(csv.toPath(), raw);
            check(TripCleanup.resume(csv, marker, "owner", raw));
            check(!csv.exists() && !marker.exists());
            for (String name : keep) check(Files.readString(dir.resolve(name)).equals("keep"));
            System.out.println("Trip cleanup checks passed");
        } finally {
            for (String name : keep) Files.deleteIfExists(dir.resolve(name));
            Files.deleteIfExists(csv.toPath());
            Files.deleteIfExists(marker.toPath());
            Files.delete(dir);
        }
    }
}
