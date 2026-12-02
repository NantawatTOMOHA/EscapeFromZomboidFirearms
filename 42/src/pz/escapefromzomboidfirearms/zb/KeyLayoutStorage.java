package pz.escapefromzomboidfirearms.zb;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.channels.OverlappingFileLockException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import zombie.ZomboidFileSystem;

/** A process-safe, profile-local store for the EFZ layout and the one-time offer. */
final class KeyLayoutStorage {
    private static final String OFFER = "TWKeyLayoutOffer";
    private static final String LAYOUT = "TWKeyLayout.ini";
    private static final String LOCK = "TWKeyLayout.lock";
    private static final int MAX_BYTES = 16 * 1024;

    private KeyLayoutStorage() {}

    private static Path directory() {
        return Path.of(ZomboidFileSystem.instance.getCacheDir()).resolve("Lua");
    }

    static String offer() {
        return readProfileFile(OFFER);
    }

    static String layout() {
        return readProfileFile(LAYOUT);
    }

    static boolean claim(boolean legacy) {
        return replace(OFFER, "", legacy ? "legacy" : "new");
    }

    static boolean writeLayout(String expected, String contents) {
        return replace(LAYOUT, expected, contents);
    }

    private static String readProfileFile(String name) {
        try {
            return read(directory().resolve(name));
        } catch (IOException | RuntimeException ignored) {
            return null;
        }
    }

    private static String read(Path path) throws IOException {
        try {
            if (Files.size(path) > MAX_BYTES) throw new IOException("oversized key layout");
            return Files.readString(path, StandardCharsets.UTF_8);
        } catch (NoSuchFileException missing) {
            return "";
        }
    }

    private static boolean replace(String name, String expected, String contents) {
        if (expected == null || contents == null || contents.isEmpty()) return false;
        byte[] bytes = contents.getBytes(StandardCharsets.UTF_8);
        if (bytes.length > MAX_BYTES) return false;
        try {
            Path dir = directory();
            Files.createDirectories(dir);
            try (FileChannel channel = FileChannel.open(dir.resolve(LOCK),
                    StandardOpenOption.CREATE, StandardOpenOption.WRITE);
                 FileLock lock = channel.tryLock()) {
                Path target = dir.resolve(name);
                if (lock == null || !read(target).equals(expected)) return false;
                Path pending = Files.createTempFile(dir, "TWKeyLayout-", ".tmp");
                try {
                    try (FileChannel output = FileChannel.open(pending, StandardOpenOption.WRITE)) {
                        ByteBuffer data = ByteBuffer.wrap(bytes);
                        while (data.hasRemaining()) output.write(data);
                        output.force(true);
                    }
                    Files.move(pending, target, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
                    return true;
                } finally {
                    Files.deleteIfExists(pending);
                }
            }
        } catch (IOException | OverlappingFileLockException | SecurityException denied) {
            return false;
        }
    }
}
