package pz.escapefromzomboidfirearms.zb;

import java.util.List;

import zombie.ZomboidFileSystem;
import zombie.Lua.LuaManager;

/**
 * Whether this mod's Lua runs in the current Lua state (task host). ZombieBuddy loads the JAR once, at the game
 * start, with the main menu's mods; a server whose mod list lacks the mod reloads the Lua without it (the player's
 * report: a Host server with an empty WorkshopItems, "loadMods(0 mods)"), and the JAR stays. The patches that would
 * still do work there (frame hooks with no request of the Lua behind them) return at once when this is false;
 * tools/check_patch_inert.py keeps every patch of the package classified.
 *
 * The answer is the mod list of ZomboidFileSystem: the mods the current Lua state loaded (loadModAndRequired adds only
 * the mods it found; B42 writes "\ModID" as well). A few string compares; the callers run once a frame or rarer.
 */
public final class ModLua {
    public static final String MOD = "EscapeFromZomboidFirearms";
    private record Cache(Object env, List<String> list, int size, int index, String entry, boolean present) { }
    private static volatile Cache cache;

    private ModLua() {}

    /**
     * True while this mod is in the mod list of the current Lua state; inlined into advice, so public. A list being
     * rewritten under a reader on another thread (a Lua reload) counts as present: the patches then behave as before.
     */
    public static boolean present() {
        try {
            Object env = LuaManager.env;
            ZomboidFileSystem fs = ZomboidFileSystem.instance;
            if (env == null || fs == null) return false;
            List<String> ids = fs.getModIDs();
            if (ids == null) return false;
            int n = ids.size();
            Cache c = cache;
            if (c != null && env == c.env && ids == c.list) {
                if (c.present) {
                    if (c.index >= 0 && c.index < n && ids.get(c.index) == c.entry) {
                        return true;
                    }
                } else if (n == 0 && c.size == 0) {
                    return false;
                }
            }
            int found = findIndex(ids, n);
            boolean present = found >= 0;
            cache = new Cache(env, ids, n, found, present ? ids.get(found) : null, present);
            return present;
        } catch (RuntimeException e) {
            return true;
        }
    }

    static boolean listed(List<String> ids) {
        return ids != null && findIndex(ids, ids.size()) >= 0;
    }

    private static int findIndex(List<String> ids, int n) {
        for (int i = 0; i < n; i++) {
            String id = ids.get(i);
            if (id != null && matchesMod(id)) return i;
        }
        return -1;
    }

    private static boolean matchesMod(String id) {
        int start = 0, end = id.length();
        while (start < end && id.charAt(start) == '\\') start++;
        while (start < end && id.charAt(start) <= ' ') start++;
        while (end > start && id.charAt(end - 1) <= ' ') end--;
        return end - start == MOD.length() && id.regionMatches(start, MOD, 0, MOD.length());
    }

    static String strip(String id) {
        int i = 0;
        while (i < id.length() && id.charAt(i) == '\\') i++;
        return id.substring(i).trim();
    }
}
