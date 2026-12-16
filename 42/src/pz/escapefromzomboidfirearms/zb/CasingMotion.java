package pz.escapefromzomboidfirearms.zb;

import java.util.List;
import me.zed_0xff.zombie_buddy.Exposer;
import zombie.iso.IsoCell;
import zombie.iso.IsoDirections;
import zombie.iso.IsoGridSquare;
import zombie.iso.IsoObject;
import zombie.iso.IsoWorld;
import zombie.iso.SpriteDetails.IsoFlagType;
import zombie.iso.objects.IsoWorldInventoryObject;

/**
 * Zero-allocation Structure-of-Arrays rigid-body cylinder engine for spent casings.
 * Simulates airborne tumble, wall/door ricochets, furniture/stairs/multi-floor drops,
 * asymmetric cylinder bounces, tapered floor rolling, and zero-blink ground handoff
 * at a fixed 120 Hz sub-step with per-frame render interpolation.
 */
@Exposer.LuaClass(name = "TWCasingMotion")
public final class CasingMotion {
    public static final int MAX_SLOTS = 256;
    public static final int LITE_MAX_SLOTS = 48;
    public static final int MAX_CAL = 64;
    public static final int MAX_EVENTS = 256;

    public static final double DT = 1.0 / 120.0;
    public static final double LEVEL = 2.44949;
    public static final double GRAVITY = 9.81 / 2.825;
    public static final double METRES_PER_TILE = 2.825 / LEVEL;
    private static final double G_TILES = GRAVITY * LEVEL;
    private static final double AIR_DRAG = 1.0 - 0.18 * DT;
    private static final double ROLL_STOP_SPEED = 0.04;
    private static final double MAX_AGE = 3.5;
    private static final double HANDOFF_SP_TIMEOUT = 0.15;
    private static final double HANDOFF_MP_TIMEOUT = 0.35;
    private static final double VIEW_BLEND_TIME = 0.14;
    private static final int MAX_SUBSTEPS = 8;
    private static final int FLUSH_SUBSTEPS = 600;

    public static final byte PHASE_AIR = 0;
    public static final byte PHASE_ROLL = 1;
    public static final byte PHASE_HANDOFF = 2;

    public static final int SOUND_FLOOR_FIRST = 0;
    public static final int SOUND_FLOOR_BOUNCE = 1;
    public static final int SOUND_WALL_RICOCHET = 2;

    public static final int SURF_CONCRETE = 0;
    public static final int SURF_METAL = 1;
    public static final int SURF_WOOD = 2;
    public static final int SURF_SOIL = 3;
    public static final int SURF_PLASTIC = 4;
    public static final int SURF_WATER = 5;

    public static final double[] RESTITUTION = {0.42, 0.44, 0.30, 0.12, 0.14, 0.05};
    public static final double[] MU_SLIDE = {0.30, 0.26, 0.34, 0.80, 0.72, 0.92};
    public static final double[] MU_ROLL = {0.05, 0.04, 0.07, 0.35, 0.25, 0.60};

    // Caliber registry (flat arrays, no per-frame lookup allocations).
    private static final String[] calKeys = new String[MAX_CAL];
    private static final double[] calRadiusM = new double[MAX_CAL];
    private static final double[] calLengthM = new double[MAX_CAL];
    private static final double[] calTaper = new double[MAX_CAL];
    private static int calCount;

    // Active SoA state.
    static final boolean[] active = new boolean[MAX_SLOTS];
    static final int[] slotId = new int[MAX_SLOTS];
    static final int[] calIdx = new int[MAX_SLOTS];
    static final byte[] phase = new byte[MAX_SLOTS];
    static final boolean[] remote = new boolean[MAX_SLOTS];
    static final int[] spawnSeed = new int[MAX_SLOTS];
    static final int[] rng = new int[MAX_SLOTS];
    static final IsoGridSquare[] sq = new IsoGridSquare[MAX_SLOTS];

    static final double[] x = new double[MAX_SLOTS];
    static final double[] y = new double[MAX_SLOTS];
    static final double[] z = new double[MAX_SLOTS];
    static final double[] prevX = new double[MAX_SLOTS];
    static final double[] prevY = new double[MAX_SLOTS];
    static final double[] prevZ = new double[MAX_SLOTS];

    static final double[] vx = new double[MAX_SLOTS];
    static final double[] vy = new double[MAX_SLOTS];
    static final double[] vz = new double[MAX_SLOTS];

    static final double[] yaw = new double[MAX_SLOTS];
    static final double[] pitch = new double[MAX_SLOTS];
    static final double[] roll = new double[MAX_SLOTS];
    static final double[] prevYaw = new double[MAX_SLOTS];
    static final double[] prevPitch = new double[MAX_SLOTS];
    static final double[] prevRoll = new double[MAX_SLOTS];

    static final double[] wyaw = new double[MAX_SLOTS];
    static final double[] wpitch = new double[MAX_SLOTS];
    static final double[] wroll = new double[MAX_SLOTS];

    static final double[] age = new double[MAX_SLOTS];
    static final double[] accum = new double[MAX_SLOTS];
    static final double[] handoffAge = new double[MAX_SLOTS];
    static final int[] handoffFrames = new int[MAX_SLOTS];
    static final boolean[] handoffRetireArmed = new boolean[MAX_SLOTS];
    static final boolean[] settleEmitted = new boolean[MAX_SLOTS];

    static final double[] viewOffX = new double[MAX_SLOTS];
    static final double[] viewOffY = new double[MAX_SLOTS];
    static final double[] viewOffZ = new double[MAX_SLOTS];
    static final boolean[] hasViewOff = new boolean[MAX_SLOTS];

    static final int[] hits = new int[MAX_SLOTS];
    static final int[] wallHits = new int[MAX_SLOTS];
    static final byte[] lastSurface = new byte[MAX_SLOTS];
    static final long[] birthOrder = new long[MAX_SLOTS];

    // Zero-alloc sound event queue (cleared on each step, exposed 1-based to Lua).
    private static final double[] sndX = new double[MAX_EVENTS];
    private static final double[] sndY = new double[MAX_EVENTS];
    private static final double[] sndZ = new double[MAX_EVENTS];
    private static final int[] sndCal = new int[MAX_EVENTS];
    private static final int[] sndSurface = new int[MAX_EVENTS];
    private static final double[] sndIntensity = new double[MAX_EVENTS];
    private static final int[] sndKind = new int[MAX_EVENTS];
    private static int soundCount;

    // Zero-alloc settle event queue (cleared on each step, exposed 1-based to Lua).
    private static final int[] setSlot = new int[MAX_EVENTS];
    private static final double[] setX = new double[MAX_EVENTS];
    private static final double[] setY = new double[MAX_EVENTS];
    private static final double[] setZ = new double[MAX_EVENTS];
    private static final double[] setYaw = new double[MAX_EVENTS];
    private static final int[] setCal = new int[MAX_EVENTS];
    private static final int[] setSeed = new int[MAX_EVENTS];
    private static final boolean[] setRemote = new boolean[MAX_EVENTS];
    private static int settleCount;

    private static volatile boolean anyActive;
    private static int activeSlots;
    private static int maxActive = MAX_SLOTS;
    private static boolean liteMode;
    private static boolean physicsEnabled = true;
    private static int nextSlotId = 1;
    private static long nextBirth = 1L;

    // Diagnostic counters.
    private static long statSpawned, statSettled, statOverflows, statWallHits, statFloorBounces;

    private CasingMotion() { }

    public static boolean hasAnyActive() {
        return anyActive;
    }

    public static boolean needsStep() {
        return anyActive || soundCount > 0 || settleCount > 0 || CasingRender.hasPendingEvents();
    }

    public static int activeCount() {
        return activeSlots;
    }

    public static boolean isPhysicsEnabled() {
        return physicsEnabled;
    }

    public static void configure(boolean lite) {
        configure(lite, physicsEnabled);
    }

    public static void configure(boolean lite, boolean physics) {
        liteMode = lite;
        physicsEnabled = physics;
        maxActive = lite ? LITE_MAX_SLOTS : MAX_SLOTS;
        if (!physicsEnabled) {
            for (int i = 0; i < MAX_SLOTS; i++) {
                if (active[i]) {
                    forceSettleAndFree(i, !remote[i]);
                }
            }
            return;
        }
        while (activeSlots > maxActive) {
            int victim = pickOverflowVictim();
            if (victim < 0) break;
            forceSettleAndFree(victim, !remote[victim]);
        }
    }

    public static void clear() {
        for (int i = 0; i < MAX_SLOTS; i++) {
            active[i] = false;
            sq[i] = null;
        }
        activeSlots = 0;
        anyActive = false;
        soundCount = 0;
        settleCount = 0;
    }

    public static int registerCaliber(String calKey, double radiusM, double lengthM, double taper) {
        if (calKey == null || calKey.isEmpty()) return -1;
        for (int i = 0; i < calCount; i++) {
            if (calKey.equals(calKeys[i])) {
                calRadiusM[i] = clamp(radiusM, 0.0025, 0.025);
                calLengthM[i] = clamp(lengthM, 0.010, 0.140);
                calTaper[i] = clamp(taper, 0.0, 1.0);
                return i;
            }
        }
        if (calCount >= MAX_CAL) return calCount - 1;
        int idx = calCount++;
        calKeys[idx] = calKey;
        calRadiusM[idx] = clamp(radiusM, 0.0025, 0.025);
        calLengthM[idx] = clamp(lengthM, 0.010, 0.140);
        calTaper[idx] = clamp(taper, 0.0, 1.0);
        return idx;
    }

    static int ensureCaliber(String calKey) {
        if (calKey == null || calKey.isEmpty()) return -1;
        for (int i = 0; i < calCount; i++) {
            if (calKey.equals(calKeys[i])) return i;
        }
        return registerCaliber(calKey, 0.0050, 0.035, 0.25);
    }

    public static String caliberKey(int idx) {
        return (idx >= 0 && idx < calCount) ? calKeys[idx] : null;
    }

    static double caliberRadiusM(int idx) {
        return (idx >= 0 && idx < calCount) ? calRadiusM[idx] : 0.0050;
    }

    static double caliberLengthM(int idx) {
        return (idx >= 0 && idx < calCount) ? calLengthM[idx] : 0.035;
    }

    static double caliberTaper(int idx) {
        return (idx >= 0 && idx < calCount) ? calTaper[idx] : 0.25;
    }

    public static int nextRng(int s) {
        if (s == 0) s = 0x9E3779B9;
        s ^= (s << 13);
        s ^= (s >>> 17);
        s ^= (s << 5);
        return s == 0 ? 0x9E3779B9 : s;
    }

    public static double u01(int s) {
        return (s & 0x7FFFFFFF) / 2147483648.0;
    }

    private static double clamp(double v, double lo, double hi) {
        return v < lo ? lo : (v > hi ? hi : v);
    }

    static double wrap360(double deg) {
        double r = deg % 360.0;
        return r < 0.0 ? r + 360.0 : r;
    }

    static double lerpAngle(double a, double b, double t) {
        double d = ((b - a + 540.0) % 360.0) - 180.0;
        return wrap360(a + d * t);
    }

    private static double clampTileCoord(double coord, int tile) {
        return clamp(coord, tile + 0.001, tile + 0.999);
    }

    private static IsoCell currentCell() {
        IsoWorld world = IsoWorld.instance;
        return world == null ? null : world.currentCell;
    }

    public static int spawn(
            String calKey,
            double sx, double sy, double sz,
            double svx, double svy, double svz,
            double syaw, double spitch, double sroll,
            double swyaw, double swpitch, double swroll,
            int seed,
            double vox, double voy, double voz,
            boolean isRemote) {
        if (!physicsEnabled) return 0;
        IsoCell cell = currentCell();
        if (cell == null) return 0;
        int tx = (int) Math.floor(sx);
        int ty = (int) Math.floor(sy);
        int tz = Math.max(-32, Math.min(31, (int) Math.floor(sz)));
        IsoGridSquare startSq = cell.getGridSquare(tx, ty, tz);
        if (startSq == null) return 0;
        int cIdx = ensureCaliber(calKey);
        if (cIdx < 0) return 0;

        int slot = findFreeSlot();
        if (slot < 0) {
            slot = pickOverflowVictim();
            if (slot < 0) return 0;
            forceSettleAndFree(slot, true);
            statOverflows++;
        }

        int id = nextSlotId++;
        if (nextSlotId <= 0) nextSlotId = 1;
        int s = seed == 0 ? 0x9E3779B9 : seed;

        active[slot] = true;
        slotId[slot] = id;
        calIdx[slot] = cIdx;
        phase[slot] = PHASE_AIR;
        remote[slot] = isRemote;
        spawnSeed[slot] = seed;
        rng[slot] = s;
        sq[slot] = startSq;

        x[slot] = prevX[slot] = sx;
        y[slot] = prevY[slot] = sy;
        z[slot] = prevZ[slot] = sz;
        vx[slot] = svx;
        vy[slot] = svy;
        vz[slot] = svz;

        double y0 = wrap360(syaw);
        double p0 = wrap360(spitch);
        double r0 = wrap360(sroll);
        yaw[slot] = prevYaw[slot] = y0;
        pitch[slot] = prevPitch[slot] = p0;
        roll[slot] = prevRoll[slot] = r0;
        wyaw[slot] = swyaw;
        wpitch[slot] = swpitch;
        wroll[slot] = swroll;

        age[slot] = 0.0;
        accum[slot] = 0.0;
        handoffAge[slot] = 0.0;
        handoffFrames[slot] = 0;
        handoffRetireArmed[slot] = false;
        settleEmitted[slot] = false;

        boolean hasOff = (vox != 0.0 || voy != 0.0 || voz != 0.0);
        hasViewOff[slot] = hasOff;
        viewOffX[slot] = vox;
        viewOffY[slot] = voy;
        viewOffZ[slot] = voz;

        hits[slot] = 0;
        wallHits[slot] = 0;
        lastSurface[slot] = SURF_CONCRETE;
        birthOrder[slot] = nextBirth++;

        activeSlots++;
        anyActive = true;
        statSpawned++;
        return id;
    }

    public static boolean hasActiveSeed(int seed) {
        if (!anyActive || seed == 0) return false;
        for (int i = 0; i < MAX_SLOTS; i++) {
            if (active[i] && spawnSeed[i] == seed) return true;
        }
        return false;
    }

    private static int findFreeSlot() {
        if (activeSlots >= maxActive) return -1;
        for (int i = 0; i < maxActive; i++) {
            if (!active[i]) return i;
        }
        return -1;
    }

    private static int pickOverflowVictim() {
        int best = -1;
        int bestPri = -1;
        long bestBirth = Long.MAX_VALUE;
        for (int i = 0; i < MAX_SLOTS; i++) {
            if (!active[i]) continue;
            // Evict handoff first (2), then roll (1), then air (0); oldest within priority.
            int pri = phase[i];
            if (pri > bestPri || (pri == bestPri && birthOrder[i] < bestBirth)) {
                bestPri = pri;
                bestBirth = birthOrder[i];
                best = i;
            }
        }
        return best;
    }

    private static void freeSlot(int i) {
        if (!active[i]) return;
        active[i] = false;
        sq[i] = null;
        activeSlots--;
        if (activeSlots <= 0) {
            activeSlots = 0;
            anyActive = false;
        }
    }

    private static void forceSettleAndFree(int i, boolean emitIfPending) {
        if (!active[i]) return;
        if (emitIfPending && !settleEmitted[i]) {
            IsoGridSquare s = sq[i];
            if (s != null) {
                x[i] = clampTileCoord(x[i], s.getX());
                y[i] = clampTileCoord(y[i], s.getY());
                z[i] = surfaceHeight(s, x[i], y[i], z[i]);
            }
            pitch[i] = 0.0;
            roll[i] = 0.0;
            emitSettle(i);
        }
        freeSlot(i);
    }

    private static void emitSound(double ex, double ey, double ez, int cIdx, int surf, double intensity, int kind) {
        if (soundCount >= MAX_EVENTS) return;
        int k = soundCount++;
        sndX[k] = ex;
        sndY[k] = ey;
        sndZ[k] = ez;
        sndCal[k] = cIdx;
        sndSurface[k] = surf;
        sndIntensity[k] = clamp(intensity, 0.05, 1.0);
        sndKind[k] = kind;
    }

    private static void emitSettle(int i) {
        if (settleEmitted[i]) return;
        settleEmitted[i] = true;
        statSettled++;
        if (settleCount >= MAX_EVENTS) return;
        int k = settleCount++;
        setSlot[k] = slotId[i];
        setX[k] = x[i];
        setY[k] = y[i];
        setZ[k] = z[i];
        setYaw[k] = wrap360(yaw[i]);
        setCal[k] = calIdx[i];
        setSeed[k] = spawnSeed[i];
        setRemote[k] = remote[i];
    }

    private static void enterHandoff(int i) {
        IsoGridSquare s = sq[i];
        if (s != null) {
            x[i] = clampTileCoord(x[i], s.getX());
            y[i] = clampTileCoord(y[i], s.getY());
            double floorZ = surfaceHeight(s, x[i], y[i], z[i]);
            z[i] = floorZ;
        }
        prevX[i] = x[i];
        prevY[i] = y[i];
        prevZ[i] = z[i];
        vx[i] = 0.0;
        vy[i] = 0.0;
        vz[i] = 0.0;
        pitch[i] = prevPitch[i] = 0.0;
        roll[i] = prevRoll[i] = 0.0;
        prevYaw[i] = yaw[i];
        wyaw[i] = 0.0;
        wpitch[i] = 0.0;
        wroll[i] = 0.0;
        hasViewOff[i] = false;
        phase[i] = PHASE_HANDOFF;
        handoffAge[i] = 0.0;
        handoffFrames[i] = 0;
        emitSettle(i);
    }

    static int classifySurface(IsoGridSquare square) {
        if (square == null) return SURF_CONCRETE;
        IsoObject floor = square.getFloor();
        if (floor == null) return SURF_CONCRETE;
        var props = floor.getProperties();
        if (props == null) return SURF_CONCRETE;
        if (props.has(IsoFlagType.water)) return SURF_WATER;
        String mat = props.get("FootstepMaterial");
        if (mat == null || mat.isEmpty()) return SURF_CONCRETE;
        return switch (mat) {
            case "Metal", "MetalGrate", "Iron" -> SURF_METAL;
            case "Wood", "WoodFloor", "Planks" -> SURF_WOOD;
            case "Grass", "Dirt", "Sand", "Snow", "Mud" -> SURF_SOIL;
            case "Carpet", "Fabric", "Plastic", "Linoleum" -> SURF_PLASTIC;
            case "Water" -> SURF_WATER;
            case "Concrete", "Ceramic", "Gravel", "Tile", "Stone", "Asphalt" -> SURF_CONCRETE;
            default -> {
                String low = mat.toLowerCase();
                if (low.contains("metal") || low.contains("iron")) yield SURF_METAL;
                if (low.contains("wood") || low.contains("plank")) yield SURF_WOOD;
                if (low.contains("water")) yield SURF_WATER;
                if (low.contains("carpet") || low.contains("plastic")) yield SURF_PLASTIC;
                if (low.contains("grass") || low.contains("dirt") || low.contains("sand") || low.contains("snow")) yield SURF_SOIL;
                yield SURF_CONCRETE;
            }
        };
    }

    static double surfaceHeight(IsoGridSquare square, double wx, double wy, double refZ) {
        if (square == null) return Math.floor(refZ);
        float lx = (float) clamp(wx - square.getX(), 0.001, 0.999);
        float ly = (float) clamp(wy - square.getY(), 0.001, 0.999);
        double baseZ = square.getApparentZ(lx, ly);
        List<IsoObject> objs = square.getObjects();
        if (objs == null || objs.isEmpty()) return baseZ;
        double bestZ = baseZ;
        int sqZ = square.getZ();
        for (int k = 0, n = objs.size(); k < n; k++) {
            IsoObject obj = objs.get(k);
            if (obj == null || obj instanceof IsoWorldInventoryObject) continue;
            if (!obj.isTableSurface()) continue;
            float offsetPx = obj.getSurfaceOffsetNoTable();
            if (offsetPx <= 1.0f || offsetPx >= 88.0f) continue;
            double tableZ = sqZ + offsetPx / 96.0;
            if (tableZ > bestZ + 0.02 && tableZ <= refZ + 0.08) {
                bestZ = tableZ;
            }
        }
        return bestZ;
    }

    private static boolean hasTableSurfaceBelow(IsoGridSquare square, double refZ) {
        if (square == null) return false;
        List<IsoObject> objs = square.getObjects();
        if (objs == null) return false;
        int sqZ = square.getZ();
        for (int k = 0, n = objs.size(); k < n; k++) {
            IsoObject obj = objs.get(k);
            if (obj == null || obj instanceof IsoWorldInventoryObject) continue;
            if (!obj.isTableSurface()) continue;
            float offsetPx = obj.getSurfaceOffsetNoTable();
            if (offsetPx > 1.0f && offsetPx < 88.0f) {
                double tableZ = sqZ + offsetPx / 96.0;
                if (tableZ <= refZ + 0.08) return true;
            }
        }
        return false;
    }

    private static boolean cross(int i, IsoCell cell, int tx, int ty) {
        IsoGridSquare cur = sq[i];
        IsoGridSquare next = cell.getGridSquare(tx, ty, cur.getZ());
        if (next == null || cur.isBlockedTo(next)) return false;
        sq[i] = next;
        return true;
    }

    private static void bounceWallX(int i, boolean emitSoundAllowed) {
        IsoGridSquare cur = sq[i];
        x[i] = vx[i] > 0.0 ? cur.getX() + 0.96 : cur.getX() + 0.04;
        int s = nextRng(rng[i]);
        double u1 = u01(s);
        s = nextRng(s);
        double u2 = u01(s) * 2.0 - 1.0;
        rng[i] = s;
        double speed = Math.hypot(vx[i], vy[i]);
        double ew = 0.35 + 0.10 * u1;
        vx[i] = -vx[i] * ew;
        vy[i] = vy[i] * 0.68 + u2 * 0.22 * speed;
        wyaw[i] = wyaw[i] * 0.6 + u2 * 420.0;
        wpitch[i] = wpitch[i] * 0.6 + (u1 - 0.5) * 360.0;
        statWallHits++;
        if (emitSoundAllowed && !liteMode && wallHits[i] < 2 && speed > 0.35) {
            emitSound(x[i], y[i], z[i], calIdx[i], SURF_CONCRETE, clamp(speed / 3.0, 0.15, 0.85), SOUND_WALL_RICOCHET);
            wallHits[i]++;
        }
    }

    private static void bounceWallY(int i, boolean emitSoundAllowed) {
        IsoGridSquare cur = sq[i];
        y[i] = vy[i] > 0.0 ? cur.getY() + 0.96 : cur.getY() + 0.04;
        int s = nextRng(rng[i]);
        double u1 = u01(s);
        s = nextRng(s);
        double u2 = u01(s) * 2.0 - 1.0;
        rng[i] = s;
        double speed = Math.hypot(vx[i], vy[i]);
        double ew = 0.35 + 0.10 * u1;
        vy[i] = -vy[i] * ew;
        vx[i] = vx[i] * 0.68 + u2 * 0.22 * speed;
        wyaw[i] = wyaw[i] * 0.6 + u2 * 420.0;
        wpitch[i] = wpitch[i] * 0.6 + (u1 - 0.5) * 360.0;
        statWallHits++;
        if (emitSoundAllowed && !liteMode && wallHits[i] < 2 && speed > 0.35) {
            emitSound(x[i], y[i], z[i], calIdx[i], SURF_CONCRETE, clamp(speed / 3.0, 0.15, 0.85), SOUND_WALL_RICOCHET);
            wallHits[i]++;
        }
    }

    private static void stepAir(int i, IsoCell cell) {
        IsoGridSquare cur = sq[i];
        if (cur == null) {
            enterHandoff(i);
            return;
        }
        double refZ = z[i];
        vx[i] *= AIR_DRAG;
        vy[i] *= AIR_DRAG;
        vz[i] -= GRAVITY * DT;

        double nx = x[i] + vx[i] * DT;
        int tx = (int) Math.floor(nx);
        if (tx == sq[i].getX() || cross(i, cell, tx, sq[i].getY())) {
            x[i] = nx;
        } else {
            bounceWallX(i, true);
        }

        double ny = y[i] + vy[i] * DT;
        int ty = (int) Math.floor(ny);
        if (ty == sq[i].getY() || cross(i, cell, sq[i].getX(), ty)) {
            y[i] = ny;
        } else {
            bounceWallY(i, true);
        }

        z[i] += vz[i] * DT;
        age[i] += DT;
        yaw[i] = wrap360(yaw[i] + wyaw[i] * DT);
        pitch[i] = wrap360(pitch[i] + wpitch[i] * DT);
        roll[i] = wrap360(roll[i] + wroll[i] * DT);

        cur = sq[i];
        double floorZ = surfaceHeight(cur, x[i], y[i], refZ);
        if (z[i] > floorZ) {
            if (age[i] > MAX_AGE) enterHandoff(i);
            return;
        }

        // Drop through open floors, balconies, or stairwells when no table catches the shell.
        if (floorZ <= cur.getZ() + 0.01 && cur.getZ() > -32 && !cur.TreatAsSolidFloor()
                && !cur.HasStairs() && !cur.hasSlopedSurface() && !hasTableSurfaceBelow(cur, refZ)) {
            IsoGridSquare below = cell.getGridSquare(cur.getX(), cur.getY(), cur.getZ() - 1);
            if (below != null) {
                sq[i] = below;
                return;
            }
        }

        z[i] = floorZ;
        int surf = classifySurface(cur);
        lastSurface[i] = (byte) surf;
        double impactV = Math.abs(vz[i]) * LEVEL + 0.25 * Math.hypot(vx[i], vy[i]);
        int h = hits[i]++;
        statFloorBounces++;

        if (h == 0) {
            emitSound(x[i], y[i], z[i], calIdx[i], surf, clamp(impactV / 2.6, 0.20, 1.0), SOUND_FLOOR_FIRST);
        } else if (h == 1 && !liteMode && impactV > 0.45 && surf <= SURF_WOOD) {
            emitSound(x[i], y[i], z[i], calIdx[i], surf, clamp(impactV / 3.2, 0.10, 0.55), SOUND_FLOOR_BOUNCE);
        }

        // Lite mode or water settles immediately on first contact.
        if (liteMode || surf == SURF_WATER) {
            enterHandoff(i);
            return;
        }

        // Soft surfaces (soil/carpet) allow at most one small damped hop before settling.
        if (surf >= SURF_SOIL) {
            if (h >= 1 || -vz[i] < 0.45) {
                enterHandoff(i);
                return;
            }
            int s = nextRng(rng[i]);
            double u1 = u01(s);
            s = nextRng(s);
            double u2 = u01(s) * 2.0 - 1.0;
            rng[i] = s;
            double downSpeed = -vz[i];
            vz[i] = downSpeed * RESTITUTION[surf] * (0.85 + 0.30 * u1);
            applyBounceDeflection(i, surf, u2, u1, downSpeed);
            return;
        }

        // Hard or semi-hard surface: transition into cylinder rolling when vertical energy is low.
        if (-vz[i] < 0.18 || h >= 3) {
            phase[i] = PHASE_ROLL;
            vz[i] = 0.0;
            pitch[i] = 0.0;
            wpitch[i] = 0.0;
            wyaw[i] = 0.0;
            vx[i] *= 0.82;
            vy[i] *= 0.82;
            return;
        }

        // Asymmetric cylinder bounce with orientation-coupled azimuth deflection.
        int s = nextRng(rng[i]);
        double u1 = u01(s);
        s = nextRng(s);
        double u2 = u01(s) * 2.0 - 1.0;
        rng[i] = s;
        double downSpeed = -vz[i];
        double e = RESTITUTION[surf] * (0.85 + 0.30 * u1);
        vz[i] = downSpeed * e;
        applyBounceDeflection(i, surf, u2, u1, downSpeed);
    }

    // Tangential impulse is bounded by Coulomb friction and the shell's effective contact mass.
    private static double tangentialRetention(double vx, double vy, int surface, double normalDelta) {
        double speed = Math.sqrt(vx * vx + vy * vy);
        return speed > 0.0 ? 1.0 - Math.min(0.5, MU_SLIDE[surface] * normalDelta * LEVEL / speed) : 0.0;
    }

    private static void applyBounceDeflection(int i, int surf, double signedRand, double u1, double downSpeed) {
        // Couple pitch attitude with deterministic PRNG to deflect azimuth +/-15..45 deg.
        double attitude = Math.sin(Math.toRadians(2.0 * pitch[i]));
        double mix = clamp(0.65 * signedRand + 0.35 * attitude, -1.0, 1.0);
        double deflectRad = Math.toRadians((15.0 + 30.0 * u1) * mix);
        double cs = Math.cos(deflectRad);
        double sn = Math.sin(deflectRad);
        double keep = tangentialRetention(vx[i], vy[i], surf, downSpeed + vz[i]);
        double oldX = vx[i];
        vx[i] = (oldX * cs - vy[i] * sn) * keep;
        vy[i] = (oldX * sn + vy[i] * cs) * keep;

        wyaw[i] = wyaw[i] * 0.65 + signedRand * 340.0;
        wpitch[i] = wpitch[i] * 0.65 + (u1 - 0.5) * 480.0;
        wroll[i] = wroll[i] * 0.65 + (attitude * 320.0);
    }

    private static void stepRoll(int i, IsoCell cell) {
        IsoGridSquare cur = sq[i];
        if (cur == null) {
            enterHandoff(i);
            return;
        }
        int surf = classifySurface(cur);
        lastSurface[i] = (byte) surf;

        // Downslope gravity on stairs so shells roll down steps naturally.
        if (cur.HasStairs()) {
            IsoDirections dir = cur.getStairsDirection();
            if (dir != null) {
                // Stairs ascend in dir; downslope is opposite.
                double slopeAccel = G_TILES * 0.32 * DT;
                vx[i] -= dir.dx() * slopeAccel;
                vy[i] -= dir.dy() * slopeAccel;
            }
        }

        double yawRad = Math.toRadians(yaw[i]);
        double ax = Math.cos(yawRad);
        double ay = Math.sin(yawRad);
        double px = -ay;
        double py = ax;

        double vPar = vx[i] * ax + vy[i] * ay;
        double vPerp = vx[i] * px + vy[i] * py;

        // Axial sliding friction decays vPar faster than rolling friction decays vPerp.
        double dSlide = MU_SLIDE[surf] * G_TILES * DT;
        if (Math.abs(vPar) <= dSlide) vPar = 0.0;
        else vPar -= Math.signum(vPar) * dSlide;

        double dRoll = MU_ROLL[surf] * G_TILES * DT;
        if (Math.abs(vPerp) <= dRoll) vPerp = 0.0;
        else vPerp -= Math.signum(vPerp) * dRoll;

        // Bottleneck taper causes rolling rifle casings to curve gently along an arc.
        int cIdx = calIdx[i];
        double taper = caliberTaper(cIdx);
        double lenTiles = Math.max(0.012, caliberLengthM(cIdx) / METRES_PER_TILE);
        if (taper > 0.0 && vPerp != 0.0) {
            double dYawRad = 1.35 * taper * vPerp * DT / lenTiles;
            yaw[i] = wrap360(yaw[i] + Math.toDegrees(dYawRad));
            yawRad = Math.toRadians(yaw[i]);
            ax = Math.cos(yawRad);
            ay = Math.sin(yawRad);
            px = -ay;
            py = ax;
        }

        vx[i] = vPar * ax + vPerp * px;
        vy[i] = vPar * ay + vPerp * py;

        double radTiles = Math.max(0.0025, caliberRadiusM(cIdx) / METRES_PER_TILE);
        wroll[i] = Math.toDegrees(vPerp / radTiles);
        roll[i] = wrap360(roll[i] + wroll[i] * DT);
        pitch[i] = 0.0;

        double nx = x[i] + vx[i] * DT;
        int tx = (int) Math.floor(nx);
        if (tx == sq[i].getX() || cross(i, cell, tx, sq[i].getY())) {
            x[i] = nx;
        } else {
            bounceWallX(i, false);
            yaw[i] = wrap360(yaw[i] + 22.0);
        }

        double ny = y[i] + vy[i] * DT;
        int ty = (int) Math.floor(ny);
        if (ty == sq[i].getY() || cross(i, cell, sq[i].getX(), ty)) {
            y[i] = ny;
        } else {
            bounceWallY(i, false);
            yaw[i] = wrap360(yaw[i] - 22.0);
        }

        age[i] += DT;
        cur = sq[i];
        double floorZ = surfaceHeight(cur, x[i], y[i], z[i]);

        // If the casing rolls off a table or open ledge, drop back into airborne flight.
        if (floorZ < z[i] - 0.04) {
            phase[i] = PHASE_AIR;
            vz[i] = -0.05;
            wpitch[i] = 180.0;
            return;
        }
        z[i] = floorZ;

        double hSpeed = Math.hypot(vx[i], vy[i]);
        if (hSpeed < ROLL_STOP_SPEED || age[i] > MAX_AGE) {
            enterHandoff(i);
        }
    }

    public static void clearEvents() {
        soundCount = 0;
        settleCount = 0;
    }

    public static int step(double dt, boolean flush) {
        CasingRender.drainPendingEvents();
        if (!anyActive) return 0;

        IsoCell cell = currentCell();
        double clampedDt = flush ? 0.0 : clamp(dt, 0.0, 0.25);

        for (int i = 0; i < MAX_SLOTS; i++) {
            if (!active[i]) continue;

            if (phase[i] == PHASE_HANDOFF) {
                if (flush) {
                    freeSlot(i);
                    continue;
                }
                handoffAge[i] += clampedDt;
                handoffFrames[i]++;
                boolean retire;
                if (!remote[i]) {
                    retire = (handoffRetireArmed[i] && handoffFrames[i] >= 1) || handoffAge[i] >= HANDOFF_SP_TIMEOUT;
                } else {
                    retire = handoffAge[i] >= HANDOFF_MP_TIMEOUT;
                }
                if (retire) freeSlot(i);
                continue;
            }

            if (cell == null) {
                forceSettleAndFree(i, true);
                continue;
            }

            int steps;
            if (flush) {
                steps = FLUSH_SUBSTEPS;
                accum[i] = 0.0;
            } else {
                accum[i] += clampedDt;
                steps = (int) (accum[i] / DT);
                if (steps > MAX_SUBSTEPS) {
                    steps = MAX_SUBSTEPS;
                    accum[i] = 0.0;
                } else {
                    accum[i] -= steps * DT;
                }
            }

            for (int s = 0; s < steps && phase[i] != PHASE_HANDOFF; s++) {
                prevX[i] = x[i];
                prevY[i] = y[i];
                prevZ[i] = z[i];
                prevYaw[i] = yaw[i];
                prevPitch[i] = pitch[i];
                prevRoll[i] = roll[i];
                if (phase[i] == PHASE_AIR) {
                    stepAir(i, cell);
                } else {
                    stepRoll(i, cell);
                }
            }

            if (flush) {
                if (phase[i] != PHASE_HANDOFF) {
                    enterHandoff(i);
                }
                freeSlot(i);
            }
        }
        return activeSlots;
    }

    public static void retireHandoff(int id) {
        if (!anyActive || id <= 0) return;
        for (int i = 0; i < MAX_SLOTS; i++) {
            if (active[i] && slotId[i] == id && phase[i] == PHASE_HANDOFF) {
                handoffRetireArmed[i] = true;
                return;
            }
        }
    }

    public static void notifyGroundArrived(IsoWorldInventoryObject object) {
        if (!anyActive || object == null) return;
        var item = object.getItem();
        if (item == null) return;
        String full = item.getFullType();
        if (full == null || !full.startsWith("EscapeFromZomboidFirearms.Case_")) return;
        String calKey = full.substring("EscapeFromZomboidFirearms.Case_".length());
        notifyClusterUpdated(object.getWorldPosX(), object.getWorldPosY(), object.getWorldPosZ(), calKey);
    }

    public static void notifyClusterUpdated(double wx, double wy, double wz, String calKey) {
        if (!anyActive || calKey == null) return;
        int targetCal = -1;
        for (int c = 0; c < calCount; c++) {
            if (calKey.equals(calKeys[c])) {
                targetCal = c;
                break;
            }
        }
        if (targetCal < 0) return;
        int best = -1;
        double bestDistSq = 0.35 * 0.35;
        for (int i = 0; i < MAX_SLOTS; i++) {
            if (!active[i] || phase[i] != PHASE_HANDOFF || calIdx[i] != targetCal) continue;
            if (Math.abs(z[i] - wz) > 0.5) continue;
            double dx = x[i] - wx;
            double dy = y[i] - wy;
            double d2 = dx * dx + dy * dy;
            if (d2 <= bestDistSq) {
                bestDistSq = d2;
                best = i;
            }
        }
        if (best >= 0) {
            if (remote[best]) {
                freeSlot(best);
            } else {
                handoffRetireArmed[best] = true;
            }
        }
    }

    // Package-private interpolated pose accessors for CasingRender (zero allocation).
    static double interpAlpha(int i) {
        if (phase[i] == PHASE_HANDOFF) return 1.0;
        return clamp(accum[i] / DT, 0.0, 1.0);
    }

    static double viewWeight(int i) {
        if (!hasViewOff[i] || hits[i] > 0 || phase[i] != PHASE_AIR) return 0.0;
        double w = 1.0 - age[i] / VIEW_BLEND_TIME;
        return w > 0.0 ? w : 0.0;
    }

    static double renderX(int i, double alpha) {
        double v = prevX[i] + (x[i] - prevX[i]) * alpha;
        double w = viewWeight(i);
        return w > 0.0 ? v + w * viewOffX[i] : v;
    }

    static double renderY(int i, double alpha) {
        double v = prevY[i] + (y[i] - prevY[i]) * alpha;
        double w = viewWeight(i);
        return w > 0.0 ? v + w * viewOffY[i] : v;
    }

    static double renderZ(int i, double alpha) {
        double v = prevZ[i] + (z[i] - prevZ[i]) * alpha;
        double w = viewWeight(i);
        return w > 0.0 ? v + w * viewOffZ[i] : v;
    }

    // 1-based Lua event queue accessors.
    public static int soundEventCount() { return soundCount; }
    public static double soundEventX(int i) { return (i >= 1 && i <= soundCount) ? sndX[i - 1] : 0.0; }
    public static double soundEventY(int i) { return (i >= 1 && i <= soundCount) ? sndY[i - 1] : 0.0; }
    public static double soundEventZ(int i) { return (i >= 1 && i <= soundCount) ? sndZ[i - 1] : 0.0; }
    public static String soundEventCal(int i) { return (i >= 1 && i <= soundCount) ? caliberKey(sndCal[i - 1]) : null; }
    public static int soundEventSurface(int i) { return (i >= 1 && i <= soundCount) ? sndSurface[i - 1] : 0; }
    public static double soundEventIntensity(int i) { return (i >= 1 && i <= soundCount) ? sndIntensity[i - 1] : 0.0; }
    public static int soundEventKind(int i) { return (i >= 1 && i <= soundCount) ? sndKind[i - 1] : 0; }

    public static int settleEventCount() { return settleCount; }
    public static int settleEventSlot(int i) { return (i >= 1 && i <= settleCount) ? setSlot[i - 1] : 0; }
    public static double settleEventX(int i) { return (i >= 1 && i <= settleCount) ? setX[i - 1] : 0.0; }
    public static double settleEventY(int i) { return (i >= 1 && i <= settleCount) ? setY[i - 1] : 0.0; }
    public static double settleEventZ(int i) { return (i >= 1 && i <= settleCount) ? setZ[i - 1] : 0.0; }
    public static double settleEventYaw(int i) { return (i >= 1 && i <= settleCount) ? setYaw[i - 1] : 0.0; }
    public static String settleEventCal(int i) { return (i >= 1 && i <= settleCount) ? caliberKey(setCal[i - 1]) : null; }
    public static int settleEventSeed(int i) { return (i >= 1 && i <= settleCount) ? setSeed[i - 1] : 0; }
    public static boolean settleEventRemote(int i) { return i >= 1 && i <= settleCount && setRemote[i - 1]; }

    public static String stats() {
        int air = 0, rolling = 0, handoff = 0;
        for (int i = 0; i < MAX_SLOTS; i++) {
            if (!active[i]) continue;
            if (phase[i] == PHASE_AIR) air++;
            else if (phase[i] == PHASE_ROLL) rolling++;
            else handoff++;
        }
        return "active=" + activeSlots + " air=" + air + " roll=" + rolling + " handoff=" + handoff
                + " max=" + maxActive + " lite=" + liteMode + " physics=" + physicsEnabled
                + " spawned=" + statSpawned + " settled=" + statSettled
                + " overflows=" + statOverflows + " walls=" + statWallHits + " bounces=" + statFloorBounces;
    }

    /**
     * Pure deterministic flat-floor simulator with zero PZ engine dependencies.
     * Mirrors the exact stepAir/stepRoll math for headless parity tests.
     * out7: [endX, endY, endZ, endYaw, bounces, rollDist, age].
     */
    public static void simulateDeterministic(
            double sx, double sy, double sz,
            double svx, double svy, double svz,
            double syaw, double spitch, double sroll,
            double swyaw, double swpitch, double swroll,
            double radiusM, double lengthM, double taper,
            int surfaceId, boolean lite, int seed, double[] out7) {
        int surf = Math.max(0, Math.min(SURF_WATER, surfaceId));
        double cx = sx, cy = sy, cz = sz;
        double cvx = svx, cvy = svy, cvz = svz;
        double cyaw = wrap360(syaw), cpitch = wrap360(spitch), croll = wrap360(sroll);
        double cwy = swyaw, cwp = swpitch, cwr = swroll;
        int s = seed == 0 ? 0x9E3779B9 : seed;
        double cage = 0.0;
        double rollDist = 0.0;
        int chits = 0;
        byte cphase = PHASE_AIR;
        double radTiles = Math.max(0.0025, clamp(radiusM, 0.0025, 0.025) / METRES_PER_TILE);
        double lenTiles = Math.max(0.012, clamp(lengthM, 0.010, 0.140) / METRES_PER_TILE);
        double ctaper = clamp(taper, 0.0, 1.0);

        for (int step = 0; step < 600 && cphase != PHASE_HANDOFF; step++) {
            if (cphase == PHASE_AIR) {
                cvx *= AIR_DRAG;
                cvy *= AIR_DRAG;
                cvz -= GRAVITY * DT;
                cx += cvx * DT;
                cy += cvy * DT;
                cz += cvz * DT;
                cage += DT;
                cyaw = wrap360(cyaw + cwy * DT);
                cpitch = wrap360(cpitch + cwp * DT);
                croll = wrap360(croll + cwr * DT);
                if (cz <= 0.0) {
                    cz = 0.0;
                    int h = chits++;
                    if (lite || surf == SURF_WATER) {
                        cphase = PHASE_HANDOFF;
                    } else if (surf >= SURF_SOIL) {
                        if (h >= 1 || -cvz < 0.45) {
                            cphase = PHASE_HANDOFF;
                        } else {
                            s = nextRng(s);
                            double u1 = u01(s);
                            s = nextRng(s);
                            double u2 = u01(s) * 2.0 - 1.0;
                            double down = -cvz;
                            cvz = down * RESTITUTION[surf] * (0.85 + 0.30 * u1);
                            double att = Math.sin(Math.toRadians(2.0 * cpitch));
                            double mix = clamp(0.65 * u2 + 0.35 * att, -1.0, 1.0);
                            double dr = Math.toRadians((15.0 + 30.0 * u1) * mix);
                            double cs = Math.cos(dr), sn = Math.sin(dr);
                            double keep = tangentialRetention(cvx, cvy, surf, down + cvz);
                            double oldX = cvx;
                            cvx = (oldX * cs - cvy * sn) * keep;
                            cvy = (oldX * sn + cvy * cs) * keep;
                            cwy = cwy * 0.65 + u2 * 340.0;
                            cwp = cwp * 0.65 + (u1 - 0.5) * 480.0;
                            cwr = cwr * 0.65 + att * 320.0;
                        }
                    } else if (-cvz < 0.18 || h >= 3) {
                        cphase = PHASE_ROLL;
                        cvz = 0.0;
                        cpitch = 0.0;
                        cwp = 0.0;
                        cwy = 0.0;
                        cvx *= 0.82;
                        cvy *= 0.82;
                    } else {
                        s = nextRng(s);
                        double u1 = u01(s);
                        s = nextRng(s);
                        double u2 = u01(s) * 2.0 - 1.0;
                        double down = -cvz;
                        cvz = down * RESTITUTION[surf] * (0.85 + 0.30 * u1);
                        double att = Math.sin(Math.toRadians(2.0 * cpitch));
                        double mix = clamp(0.65 * u2 + 0.35 * att, -1.0, 1.0);
                        double dr = Math.toRadians((15.0 + 30.0 * u1) * mix);
                        double cs = Math.cos(dr), sn = Math.sin(dr);
                        double keep = tangentialRetention(cvx, cvy, surf, down + cvz);
                        double oldX = cvx;
                        cvx = (oldX * cs - cvy * sn) * keep;
                        cvy = (oldX * sn + cvy * cs) * keep;
                        cwy = cwy * 0.65 + u2 * 340.0;
                        cwp = cwp * 0.65 + (u1 - 0.5) * 480.0;
                        cwr = cwr * 0.65 + att * 320.0;
                    }
                } else if (cage > MAX_AGE) {
                    cphase = PHASE_HANDOFF;
                }
            } else {
                double yr = Math.toRadians(cyaw);
                double ax = Math.cos(yr), ay = Math.sin(yr);
                double px = -ay, py = ax;
                double vPar = cvx * ax + cvy * ay;
                double vPerp = cvx * px + cvy * py;
                double dSlide = MU_SLIDE[surf] * G_TILES * DT;
                if (Math.abs(vPar) <= dSlide) vPar = 0.0;
                else vPar -= Math.signum(vPar) * dSlide;
                double dRoll = MU_ROLL[surf] * G_TILES * DT;
                if (Math.abs(vPerp) <= dRoll) vPerp = 0.0;
                else vPerp -= Math.signum(vPerp) * dRoll;
                if (ctaper > 0.0 && vPerp != 0.0) {
                    cyaw = wrap360(cyaw + Math.toDegrees(1.35 * ctaper * vPerp * DT / lenTiles));
                    yr = Math.toRadians(cyaw);
                    ax = Math.cos(yr);
                    ay = Math.sin(yr);
                    px = -ay;
                    py = ax;
                }
                cvx = vPar * ax + vPerp * px;
                cvy = vPar * ay + vPerp * py;
                croll = wrap360(croll + Math.toDegrees(vPerp / radTiles) * DT);
                double dx = cvx * DT, dy = cvy * DT;
                cx += dx;
                cy += dy;
                rollDist += Math.hypot(dx, dy);
                cage += DT;
                if (Math.hypot(cvx, cvy) < ROLL_STOP_SPEED || cage > MAX_AGE) {
                    cphase = PHASE_HANDOFF;
                }
            }
        }
        if (out7 != null && out7.length >= 7) {
            out7[0] = cx;
            out7[1] = cy;
            out7[2] = cz;
            out7[3] = cyaw;
            out7[4] = chits;
            out7[5] = rollDist;
            out7[6] = cage;
        }
    }
}
