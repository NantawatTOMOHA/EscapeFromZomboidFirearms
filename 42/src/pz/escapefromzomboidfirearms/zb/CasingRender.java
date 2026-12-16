package pz.escapefromzomboidfirearms.zb;

import java.lang.invoke.MethodHandle;
import java.lang.invoke.MethodHandles;
import java.lang.invoke.MethodType;
import java.util.List;
import java.util.concurrent.ConcurrentLinkedQueue;
import me.zed_0xff.zombie_buddy.Exposer;
import me.zed_0xff.zombie_buddy.Patch;
import org.joml.Matrix4f;
import org.joml.Vector3f;
import se.krka.kahlua.vm.KahluaTable;
import zombie.core.skinnedmodel.ModelManager;
import zombie.core.skinnedmodel.model.Model;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.ModelInstanceRenderData;
import zombie.core.skinnedmodel.model.ModelMesh;
import zombie.core.skinnedmodel.model.WorldItemModelDrawer;
import zombie.core.textures.Texture;
import zombie.inventory.InventoryItem;
import zombie.inventory.InventoryItemFactory;
import zombie.iso.IsoCamera;
import zombie.iso.IsoCell;
import zombie.iso.IsoGridSquare;
import zombie.iso.IsoWorld;
import zombie.iso.objects.IsoWorldInventoryObject;
import zombie.scripting.ScriptManager;
import zombie.scripting.objects.ModelAttachment;
import zombie.scripting.objects.ModelScript;

/**
 * Direct zero-allocation renderer for airborne, rolling, handoff, and settled cluster satellite
 * spent casings in both Viewpoint (0.1.6.1 through 0.1.7) and Isometric view.
 */
@Exposer.LuaClass(name = "TWCasingRender")
public final class CasingRender {
    static final String[][] MEMBERS = {
        {"viewpoint.models.Models", "snapshot", "(Lviewpoint/core/Frame;I)V", "static"},
        {"viewpoint.core.Frame", "scene", "Lviewpoint/render/SceneData;", ""},
        {"viewpoint.core.Frame", "camX", "F", ""},
        {"viewpoint.core.Frame", "camY", "F", ""},
        {"viewpoint.core.Frame", "camZ", "F", ""},
        {"viewpoint.render.SceneData", "models", "Lviewpoint/render/ModelDraws;", ""},
        {"viewpoint.render.ModelDraws", "add", "(Lzombie/core/skinnedmodel/model/ModelMesh;Lzombie/core/skinnedmodel/model/ModelInstance;Lzombie/core/textures/Texture;Lorg/joml/Matrix4f;IIII)I", ""},
        {"viewpoint.render.ModelDraws", "material", "(IFFFF)V", ""},
        {"viewpoint.render.ModelDraws", "light", "(IFFFF)V", ""},
        {"viewpoint.render.ModelDraws", "bounds", "(ILorg/joml/Matrix4f;Lorg/joml/Vector3f;Lorg/joml/Vector3f;F)V", ""},
        {"viewpoint.light.OwnedLight", "modelLightAt", "(III)I", "static"},
        {"viewpoint.light.OwnedLight", "modelSky", "(IIIZ)F", "static"},
    };

    private static final String CASE_PREFIX = "EscapeFromZomboidFirearms.Case_";
    private static final String MODEL_PREFIX = "EscapeFromZomboidFirearms.MCase_";
    private static final float VP_LEVEL_SCALE = 2.4494896f;
    private static final float WORLD_Z_LIFT = 0.00175f;
    private static final float GOLDEN_ANGLE = 2.3999632f;

    private static final int MAX_CAL = CasingMotion.MAX_CAL;
    private static final int MAX_CLUSTERS = 512;
    public static final int ISO_SAT_YAW_BUCKETS = 16;

    // Resolved Viewpoint MethodHandles (zero boxing, identical across Viewpoint 0.1.6.1..0.1.7).
    private static volatile boolean vpReady;
    private static MethodHandle mhFrameScene;
    private static MethodHandle mhFrameCamX;
    private static MethodHandle mhFrameCamY;
    private static MethodHandle mhFrameCamZ;
    private static MethodHandle mhSceneModels;
    private static MethodHandle mhDrawsAdd;
    private static MethodHandle mhDrawsMaterial;
    private static MethodHandle mhDrawsLight;
    private static MethodHandle mhDrawsBounds;
    private static MethodHandle mhLightAt;
    private static MethodHandle mhLightSky;

    // Per-caliber cached render assets (indexed by CasingMotion calIdx).
    private static final ModelMesh[] calMesh = new ModelMesh[MAX_CAL];
    private static final Texture[] calTex = new Texture[MAX_CAL];
    private static final Matrix4f[] calBase = new Matrix4f[MAX_CAL];
    private static final int[] calCull = new int[MAX_CAL];
    private static final float[] calPivotY = new float[MAX_CAL];
    private static final boolean[] calLoaded = new boolean[MAX_CAL];
    private static final InventoryItem[] calIsoProxy = new InventoryItem[MAX_CAL];
    // Yaw-bucketed immutable proxies let WorldItemAtlas cache settled floor satellites as 2D sprites.
    private static final InventoryItem[][] calIsoSatProxy = new InventoryItem[MAX_CAL][ISO_SAT_YAW_BUCKETS];

    // Tracked settled floor clusters with TWCount >= 2.
    private static final IsoWorldInventoryObject[] clusterObj = new IsoWorldInventoryObject[MAX_CLUSTERS];
    private static final int[] clusterCal = new int[MAX_CLUSTERS];
    private static final int[] clusterCount = new int[MAX_CLUSTERS];
    private static final int[] clusterSeed = new int[MAX_CLUSTERS];
    private static int clusterLen;
    private static volatile boolean anyClusters;

    // Thread-safe bridge from InventoryItem.setWorldItem (which can run on chunk streamer threads).
    private static final ConcurrentLinkedQueue<IsoWorldInventoryObject> pendingArrived = new ConcurrentLinkedQueue<>();
    private static final ConcurrentLinkedQueue<InventoryItem> pendingRemoved = new ConcurrentLinkedQueue<>();
    private static volatile boolean hasPendingGround;

    // Mode configuration.
    private static double clusterRange = 14.0;
    private static double clusterRangeSq = 14.0 * 14.0;
    private static int maxSatellites = 5;

    // Main-thread reusable matrix scratch (zero per-frame allocation).
    private static final Matrix4f placeScratch = new Matrix4f();
    private static final Matrix4f rotScratch = new Matrix4f();

    // Counters.
    private static long drawn;
    private static long satelliteDrawn;

    private CasingRender() { }

    static boolean isCase(InventoryItem item) {
        String type = item == null ? null : item.getFullType();
        return type != null && type.startsWith(CASE_PREFIX);
    }

    static String caseCalKey(InventoryItem item) {
        String type = item == null ? null : item.getFullType();
        if (type == null || !type.startsWith(CASE_PREFIX)) return null;
        return type.substring(CASE_PREFIX.length());
    }

    public static void configure(boolean lite) {
        clusterRange = lite ? 8.0 : 14.0;
        clusterRangeSq = clusterRange * clusterRange;
        maxSatellites = lite ? 2 : 5;
    }

    public static void reset() {
        drawn = 0;
        satelliteDrawn = 0;
        clusterLen = 0;
        anyClusters = false;
        pendingArrived.clear();
        pendingRemoved.clear();
        hasPendingGround = false;
        for (int i = 0; i < MAX_CLUSTERS; i++) clusterObj[i] = null;
        for (int i = 0; i < MAX_CAL; i++) {
            calMesh[i] = null;
            calTex[i] = null;
            calBase[i] = null;
            calLoaded[i] = false;
            calIsoProxy[i] = null;
            for (int b = 0; b < ISO_SAT_YAW_BUCKETS; b++) calIsoSatProxy[i][b] = null;
        }
        resolveViewpoint();
    }

    private static void resolveViewpoint() {
        vpReady = false;
        mhFrameScene = null;
        mhFrameCamX = mhFrameCamY = mhFrameCamZ = null;
        mhSceneModels = null;
        mhDrawsAdd = mhDrawsMaterial = mhDrawsLight = mhDrawsBounds = null;
        mhLightAt = mhLightSky = null;
        try {
            MethodHandles.Lookup lookup = MethodHandles.publicLookup();
            Class<?> cModels = Class.forName("viewpoint.models.Models");
            Class<?> cFrame = Class.forName("viewpoint.core.Frame");
            Class<?> cScene = Class.forName("viewpoint.render.SceneData");
            Class<?> cDraws = Class.forName("viewpoint.render.ModelDraws");
            Class<?> cLight = Class.forName("viewpoint.light.OwnedLight");

            cModels.getDeclaredMethod("snapshot", cFrame, int.class);

            mhFrameScene = lookup.unreflectGetter(cFrame.getField("scene"))
                    .asType(MethodType.methodType(Object.class, Object.class));
            mhFrameCamX = lookup.unreflectGetter(cFrame.getField("camX"))
                    .asType(MethodType.methodType(float.class, Object.class));
            mhFrameCamY = lookup.unreflectGetter(cFrame.getField("camY"))
                    .asType(MethodType.methodType(float.class, Object.class));
            mhFrameCamZ = lookup.unreflectGetter(cFrame.getField("camZ"))
                    .asType(MethodType.methodType(float.class, Object.class));
            mhSceneModels = lookup.unreflectGetter(cScene.getField("models"))
                    .asType(MethodType.methodType(Object.class, Object.class));

            mhDrawsAdd = lookup.unreflect(cDraws.getMethod("add",
                            ModelMesh.class, ModelInstance.class, Texture.class, Matrix4f.class,
                            int.class, int.class, int.class, int.class))
                    .asType(MethodType.methodType(int.class, Object.class,
                            ModelMesh.class, ModelInstance.class, Texture.class, Matrix4f.class,
                            int.class, int.class, int.class, int.class));
            mhDrawsMaterial = lookup.unreflect(cDraws.getMethod("material",
                            int.class, float.class, float.class, float.class, float.class))
                    .asType(MethodType.methodType(void.class, Object.class,
                            int.class, float.class, float.class, float.class, float.class));
            mhDrawsLight = lookup.unreflect(cDraws.getMethod("light",
                            int.class, float.class, float.class, float.class, float.class))
                    .asType(MethodType.methodType(void.class, Object.class,
                            int.class, float.class, float.class, float.class, float.class));
            mhDrawsBounds = lookup.unreflect(cDraws.getMethod("bounds",
                            int.class, Matrix4f.class, Vector3f.class, Vector3f.class, float.class))
                    .asType(MethodType.methodType(void.class, Object.class,
                            int.class, Matrix4f.class, Vector3f.class, Vector3f.class, float.class));

            mhLightAt = lookup.unreflect(cLight.getMethod("modelLightAt", int.class, int.class, int.class))
                    .asType(MethodType.methodType(int.class, int.class, int.class, int.class));
            mhLightSky = lookup.unreflect(cLight.getMethod("modelSky", int.class, int.class, int.class, boolean.class))
                    .asType(MethodType.methodType(float.class, int.class, int.class, int.class, boolean.class));
            vpReady = true;
        } catch (Throwable unavailable) {
            vpReady = false;
        }
    }

    public static boolean airAvailable() {
        return vpReady;
    }

    public static double submitted() {
        return drawn;
    }

    public static String stats() {
        return "vpReady=" + vpReady + " drawn=" + drawn + " satellites=" + satelliteDrawn
                + " clusters=" + clusterLen + " range=" + clusterRange + " maxSat=" + maxSatellites;
    }

    // --- Per-caliber model and proxy caching (zero per-frame alloc) ---

    private static boolean ensureModel(int cIdx) {
        if (cIdx < 0 || cIdx >= MAX_CAL) return false;
        if (calLoaded[cIdx]) {
            ModelMesh m = calMesh[cIdx];
            Texture t = calTex[cIdx];
            if (m != null && m.isReady() && t != null && t.isReady()) return true;
        }
        String key = CasingMotion.caliberKey(cIdx);
        if (key == null) return false;
        ModelScript ms = ScriptManager.instance == null ? null : ScriptManager.instance.getModelScript(MODEL_PREFIX + key);
        if (ms == null) return false;
        String meshName = ms.getMeshName();
        String texName = ms.getTextureName();
        String shaderName = ms.getShaderName();
        Model model = ModelManager.instance.tryGetLoadedModel(meshName, texName, true, shaderName, true);
        if (model == null) {
            ModelManager.instance.loadAdditionalModel(meshName, texName, true, shaderName);
            model = ModelManager.instance.getLoadedModel(meshName, texName, true, shaderName);
        }
        if (model == null || model.isFailure() || !model.isReady()
                || model.mesh == null || !model.mesh.isReady()
                || model.tex == null || !model.tex.isReady()) {
            return false;
        }
        Matrix4f base = new Matrix4f().identity();
        ModelAttachment att = ms.getAttachmentById("world");
        float pivotY = 0.004f;
        if (att != null) {
            Matrix4f tmp = new Matrix4f();
            ModelInstanceRenderData.makeAttachmentTransform(att, tmp);
            tmp.invert();
            base.mul(tmp);
            Vector3f off = att.getOffset();
            if (off != null) {
                float ox = Math.abs(off.x);
                if (ox > 0.0005f && ox < 0.05f) pivotY = ox;
            }
        }
        if (ms.scale != 1.0f) {
            base.scale(ms.scale);
        }
        calMesh[cIdx] = model.mesh;
        calTex[cIdx] = model.tex;
        calBase[cIdx] = base;
        calCull[cIdx] = Math.max(0, ms.cullFace);
        calPivotY[cIdx] = pivotY;
        calLoaded[cIdx] = true;
        return true;
    }

    private static InventoryItem ensureIsoProxy(int cIdx) {
        if (cIdx < 0 || cIdx >= MAX_CAL) return null;
        InventoryItem proxy = calIsoProxy[cIdx];
        if (proxy != null) return proxy;
        String key = CasingMotion.caliberKey(cIdx);
        if (key == null) return null;
        proxy = InventoryItemFactory.CreateItem(CASE_PREFIX + key);
        calIsoProxy[cIdx] = proxy;
        return proxy;
    }

    private static InventoryItem ensureIsoSatProxy(int cIdx, double yawDeg) {
        if (cIdx < 0 || cIdx >= MAX_CAL) return null;
        int bucket = (int) Math.floor(CasingMotion.wrap360(yawDeg) * (ISO_SAT_YAW_BUCKETS / 360.0));
        if (bucket < 0) bucket = 0;
        else if (bucket >= ISO_SAT_YAW_BUCKETS) bucket = ISO_SAT_YAW_BUCKETS - 1;
        InventoryItem proxy = calIsoSatProxy[cIdx][bucket];
        if (proxy != null) return proxy;
        String key = CasingMotion.caliberKey(cIdx);
        if (key == null) return null;
        proxy = InventoryItemFactory.CreateItem(CASE_PREFIX + key);
        if (proxy != null) {
            proxy.worldXRotation = 0f;
            proxy.worldYRotation = 0f;
            proxy.worldZRotation = bucket * (360f / ISO_SAT_YAW_BUCKETS);
            calIsoSatProxy[cIdx][bucket] = proxy;
        }
        return proxy;
    }

    static boolean hasPendingEvents() {
        return hasPendingGround;
    }

    public static boolean hasIsoWork() {
        return ViewpointBridge.state() == 0 && (CasingMotion.hasAnyActive() || anyClusters || hasPendingGround);
    }

    // --- Settled floor cluster tracking ---

    private static int readClusterCount(InventoryItem item) {
        if (item == null || !item.hasModData()) return 1;
        KahluaTable md = item.getModData();
        if (md == null) return 1;
        Object raw = md.rawget("TWCount");
        if (raw instanceof Number n) return n.intValue();
        return 1;
    }

    private static int readClusterSeed(InventoryItem item, IsoWorldInventoryObject wobj) {
        if (item != null && item.hasModData()) {
            KahluaTable md = item.getModData();
            if (md != null) {
                Object raw = md.rawget("TWSeed");
                if (raw instanceof Number n) {
                    int v = n.intValue();
                    if (v != 0) return v;
                }
            }
        }
        IsoGridSquare s = wobj.getSquare();
        int h = s == null ? System.identityHashCode(wobj)
                : (s.getX() * 73856093) ^ (s.getY() * 19349663) ^ (s.getZ() * 83492791);
        return h == 0 ? 0x9E3779B9 : h;
    }

    static void enqueueGroundArrived(IsoWorldInventoryObject wobj) {
        if (wobj == null) return;
        pendingArrived.add(wobj);
        hasPendingGround = true;
    }

    static void enqueueGroundRemoved(InventoryItem item) {
        if (item == null) return;
        pendingRemoved.add(item);
        hasPendingGround = true;
    }

    private static boolean isWorldObjectLive(IsoWorldInventoryObject wobj) {
        if (wobj == null) return false;
        IsoGridSquare sq = wobj.getSquare();
        if (sq == null || sq.getChunk() == null) return false;
        List<IsoWorldInventoryObject> objs = sq.getWorldObjects();
        if (objs == null || !objs.contains(wobj)) return false;
        InventoryItem it = wobj.getItem();
        return it != null && it.getWorldItem() == wobj;
    }

    /** Main thread only: drain chunk-streamer and network world-item events into CasingMotion and cluster table. */
    static void drainPendingEvents() {
        if (!hasPendingGround) return;
        hasPendingGround = false;
        // Drain removals before arrivals so same-tick detach+reattach moves never drop the new anchor.
        InventoryItem removed;
        while ((removed = pendingRemoved.poll()) != null) {
            onWorldItemRemoved(removed);
        }
        IsoWorldInventoryObject wobj;
        while ((wobj = pendingArrived.poll()) != null) {
            CasingMotion.notifyGroundArrived(wobj);
            if (isWorldObjectLive(wobj)) {
                trackCluster(wobj);
            }
        }
        if (!pendingArrived.isEmpty() || !pendingRemoved.isEmpty()) {
            hasPendingGround = true;
        }
    }

    static void onWorldItemChanged(IsoWorldInventoryObject wobj, InventoryItem item) {
        if (wobj == null || item == null) return;
        trackCluster(wobj);
    }

    static void onWorldItemRemoved(InventoryItem item) {
        if (!anyClusters || item == null) return;
        for (int i = clusterLen - 1; i >= 0; i--) {
            IsoWorldInventoryObject o = clusterObj[i];
            if (!isWorldObjectLive(o)) {
                removeClusterAt(i);
            }
        }
    }

    public static void trackCluster(IsoWorldInventoryObject wobj) {
        if (wobj == null) return;
        if (!isWorldObjectLive(wobj)) {
            forgetCluster(wobj);
            return;
        }
        InventoryItem item = wobj.getItem();
        String calKey = caseCalKey(item);
        if (calKey == null) {
            forgetCluster(wobj);
            return;
        }
        int count = readClusterCount(item);
        if (count < 2) {
            forgetCluster(wobj);
            return;
        }
        int cIdx = CasingMotion.ensureCaliber(calKey);
        if (cIdx < 0) return;
        int seed = readClusterSeed(item, wobj);

        for (int i = 0; i < clusterLen; i++) {
            if (clusterObj[i] == wobj) {
                clusterCal[i] = cIdx;
                clusterCount[i] = count;
                clusterSeed[i] = seed;
                return;
            }
        }
        if (clusterLen >= MAX_CLUSTERS) {
            // Drop stale entries first; if still full, replace slot 0.
            pruneStaleClusters();
            if (clusterLen >= MAX_CLUSTERS) {
                removeClusterAt(0);
            }
        }
        int idx = clusterLen++;
        clusterObj[idx] = wobj;
        clusterCal[idx] = cIdx;
        clusterCount[idx] = count;
        clusterSeed[idx] = seed;
        anyClusters = true;
    }

    public static void forgetCluster(IsoWorldInventoryObject wobj) {
        if (!anyClusters || wobj == null) return;
        for (int i = clusterLen - 1; i >= 0; i--) {
            if (clusterObj[i] == wobj) {
                removeClusterAt(i);
                return;
            }
        }
    }

    private static void removeClusterAt(int idx) {
        int last = --clusterLen;
        if (idx < last) {
            clusterObj[idx] = clusterObj[last];
            clusterCal[idx] = clusterCal[last];
            clusterCount[idx] = clusterCount[last];
            clusterSeed[idx] = clusterSeed[last];
        }
        clusterObj[last] = null;
        if (clusterLen <= 0) {
            clusterLen = 0;
            anyClusters = false;
        }
    }

    private static void pruneStaleClusters() {
        for (int i = clusterLen - 1; i >= 0; i--) {
            if (!isWorldObjectLive(clusterObj[i])) {
                removeClusterAt(i);
            }
        }
    }

    public static void refreshClusters(IsoGridSquare centerSq) {
        if (centerSq == null) return;
        IsoCell cell = IsoWorld.instance == null ? null : IsoWorld.instance.currentCell;
        if (cell == null) return;
        pruneStaleClusters();
        int r = (int) Math.ceil(clusterRange);
        int cx = centerSq.getX();
        int cy = centerSq.getY();
        int cz = centerSq.getZ();
        int zMin = Math.max(-32, cz - 1);
        int zMax = Math.min(31, cz + 1);
        for (int z = zMin; z <= zMax; z++) {
            for (int dy = -r; dy <= r; dy++) {
                for (int dx = -r; dx <= r; dx++) {
                    if (dx * dx + dy * dy > r * r) continue;
                    IsoGridSquare sq = cell.getGridSquare(cx + dx, cy + dy, z);
                    if (sq == null) continue;
                    List<IsoWorldInventoryObject> objs = sq.getWorldObjects();
                    if (objs == null || objs.isEmpty()) continue;
                    for (int k = 0, n = objs.size(); k < n; k++) {
                        IsoWorldInventoryObject wobj = objs.get(k);
                        if (wobj == null) continue;
                        InventoryItem it = wobj.getItem();
                        if (isCase(it) && readClusterCount(it) >= 2) {
                            trackCluster(wobj);
                        }
                    }
                }
            }
        }
    }

    // --- Direct Viewpoint ModelDraws submission (0.1.6.1 through 0.1.7) ---

    private static void submitSingleVp(
            Object draws, float camX, float camY, float camZ,
            int cIdx, IsoGridSquare sq,
            double wx, double wy, double wz,
            double yawDeg, double pitchDeg, double rollDeg,
            float alpha) throws Throwable {
        if (!ensureModel(cIdx)) return;
        ModelMesh mesh = calMesh[cIdx];
        Texture tex = calTex[cIdx];
        Matrix4f base = calBase[cIdx];
        int cull = calCull[cIdx];
        float pivotY = calPivotY[cIdx];

        float drawZ = (float) wz + WORLD_Z_LIFT;
        placeScratch.translation(
                        -(float) (wx - camX),
                        (drawZ - camZ) * VP_LEVEL_SCALE,
                        -(float) (wy - camY))
                .scale(-1.5f, 1.5f, 1.5f);

        if (pitchDeg == 0.0 && rollDeg == 0.0) {
            placeScratch.rotateY((float) Math.toRadians(yawDeg));
        } else {
            // Negate rollDeg so +roll spins the cylinder top along +p (forward rolling direction) under local +Z -> -worldY.
            placeScratch.translate(0f, pivotY, 0f)
                    .rotateY((float) Math.toRadians(yawDeg))
                    .rotateZ((float) Math.toRadians(pitchDeg))
                    .rotateX((float) Math.toRadians(-rollDeg))
                    .translate(0f, -pivotY, 0f);
        }
        placeScratch.mul(base);

        int drawIdx = (int) mhDrawsAdd.invokeExact(draws, mesh, (ModelInstance) null, tex, placeScratch, -1, -1, cull, 3);
        mhDrawsMaterial.invokeExact(draws, drawIdx, 1f, 1f, 1f, alpha);

        int packed = sq == null ? -1 : (int) mhLightAt.invokeExact(sq.x, sq.y, sq.z);
        float lr, lg, lb;
        if (packed >= 0) {
            lr = (packed & 0xFF) / 255f;
            lg = ((packed >> 8) & 0xFF) / 255f;
            lb = ((packed >> 16) & 0xFF) / 255f;
        } else {
            lr = lg = lb = 1f;
        }
        float sky = sq == null ? 0f : (float) mhLightSky.invokeExact(sq.x, sq.y, sq.z, sq.isOutside() && !sq.haveRoof);
        mhDrawsLight.invokeExact(draws, drawIdx, lr, lg, lb, sky);
        mhDrawsBounds.invokeExact(draws, drawIdx, placeScratch, mesh.minXyz, mesh.maxXyz, 1f);
        drawn++;
    }

    public static void submitViewpoint(Object frame) {
        if (!vpReady || !ModLua.present()) return;
        drainPendingEvents();
        if (!CasingMotion.hasAnyActive() && !anyClusters) return;
        if (frame == null) return;
        try {
            Object scene = mhFrameScene.invokeExact(frame);
            if (scene == null) return;
            Object draws = mhSceneModels.invokeExact(scene);
            if (draws == null) return;
            float camX = (float) mhFrameCamX.invokeExact(frame);
            float camY = (float) mhFrameCamY.invokeExact(frame);
            float camZ = (float) mhFrameCamZ.invokeExact(frame);
            IsoCell cell = IsoWorld.instance == null ? null : IsoWorld.instance.currentCell;

            // 1. Active airborne, rolling, and handoff casings.
            if (CasingMotion.hasAnyActive()) {
                for (int i = 0; i < CasingMotion.MAX_SLOTS; i++) {
                    if (!CasingMotion.active[i]) continue;
                    double alpha = CasingMotion.interpAlpha(i);
                    double wx = CasingMotion.renderX(i, alpha);
                    double wy = CasingMotion.renderY(i, alpha);
                    double wz = CasingMotion.renderZ(i, alpha);
                    double ryaw = CasingMotion.lerpAngle(CasingMotion.prevYaw[i], CasingMotion.yaw[i], alpha);
                    double rpitch = CasingMotion.phase[i] == CasingMotion.PHASE_AIR
                            ? CasingMotion.lerpAngle(CasingMotion.prevPitch[i], CasingMotion.pitch[i], alpha) : 0.0;
                    double rroll = CasingMotion.phase[i] == CasingMotion.PHASE_HANDOFF
                            ? 0.0 : CasingMotion.lerpAngle(CasingMotion.prevRoll[i], CasingMotion.roll[i], alpha);

                    IsoGridSquare sq = CasingMotion.sq[i];
                    if (cell != null && sq != null) {
                        int tx = (int) Math.floor(wx);
                        int ty = (int) Math.floor(wy);
                        if (tx != sq.x || ty != sq.y) {
                            IsoGridSquare other = cell.getGridSquare(tx, ty, sq.z);
                            if (other != null) sq = other;
                        }
                    }
                    submitSingleVp(draws, camX, camY, camZ, CasingMotion.calIdx[i], sq, wx, wy, wz, ryaw, rpitch, rroll, 1f);
                }
            }

            // 2. Settled floor cluster satellites (TWCount >= 2).
            if (anyClusters) {
                for (int k = clusterLen - 1; k >= 0; k--) {
                    IsoWorldInventoryObject wobj = clusterObj[k];
                    if (!isWorldObjectLive(wobj)) {
                        removeClusterAt(k);
                        continue;
                    }
                    InventoryItem item = wobj.getItem();
                    IsoGridSquare sq = wobj.getSquare();
                    double ax = wobj.getWorldPosX();
                    double ay = wobj.getWorldPosY();
                    double az = wobj.getWorldPosZ();
                    double dx = ax - camX;
                    double dy = ay - camY;
                    if (dx * dx + dy * dy > clusterRangeSq || Math.abs(az - camZ) > 3.5) continue;

                    int count = readClusterCount(item);
                    if (count < 2) {
                        removeClusterAt(k);
                        continue;
                    }
                    clusterCount[k] = count;
                    int sats = Math.min(count - 1, maxSatellites);
                    int s = clusterSeed[k];
                    int cIdx = clusterCal[k];
                    s = CasingMotion.nextRng(s);
                    double baseAngle = CasingMotion.u01(s) * Math.PI * 2.0;
                    boolean sloped = sq.HasStairs() || sq.hasSlopedSurface();

                    for (int m = 0; m < sats; m++) {
                        s = CasingMotion.nextRng(s);
                        double u1 = CasingMotion.u01(s);
                        s = CasingMotion.nextRng(s);
                        double u2 = CasingMotion.u01(s);
                        double ang = baseAngle + m * GOLDEN_ANGLE + (u1 - 0.5) * 0.45;
                        double radius = 0.045 + 0.175 * Math.sqrt((m + 0.5) / sats) * (0.75 + 0.5 * u1);
                        double sx = clamp(ax + Math.cos(ang) * radius, sq.x + 0.03, sq.x + 0.97);
                        double sy = clamp(ay + Math.sin(ang) * radius, sq.y + 0.03, sq.y + 0.97);
                        double sz = sloped
                                ? sq.getApparentZ((float) clamp(sx - sq.x, 0.001, 0.999), (float) clamp(sy - sq.y, 0.001, 0.999))
                                : ((az > sq.z + 0.02) ? az : CasingMotion.surfaceHeight(sq, sx, sy, az));
                        double syaw = u2 * 360.0;
                        submitSingleVp(draws, camX, camY, camZ, cIdx, sq, sx, sy, sz, syaw, 0.0, 0.0, 1f);
                        satelliteDrawn++;
                    }
                }
            }
        } catch (Throwable ignored) {
            // Optional Viewpoint integration: never break native snapshot rendering.
        }
    }

    // --- Isometric true 3-axis tumble, roll, and cluster satellite rendering ---

    private static void submitSingleIso(
            int cIdx, IsoGridSquare sq,
            double wx, double wy, double wz,
            double yawDeg, double pitchDeg, double rollDeg) {
        if (sq == null) return;
        InventoryItem proxy = ensureIsoProxy(cIdx);
        if (proxy == null) return;

        if (pitchDeg == 0.0 && rollDeg == 0.0) {
            proxy.worldXRotation = 0f;
            proxy.worldYRotation = 0f;
            proxy.worldZRotation = (float) yawDeg;
        } else {
            // Decompose Ry(yaw) * Rz(pitch) * Rx(-roll) into ItemModelRenderer's Rx(worldX) * Ry(worldZ) * Rz(worldY).
            rotScratch.identity()
                    .rotateY((float) Math.toRadians(yawDeg))
                    .rotateZ((float) Math.toRadians(pitchDeg))
                    .rotateX((float) Math.toRadians(-rollDeg));
            float sy = Math.max(-1f, Math.min(1f, rotScratch.m20()));
            float ey = (float) Math.asin(sy);
            float ex, ez;
            if (Math.abs(sy) < 0.9999f) {
                ex = (float) Math.atan2(-rotScratch.m21(), rotScratch.m22());
                ez = (float) Math.atan2(-rotScratch.m10(), rotScratch.m00());
            } else {
                ex = (float) Math.atan2(rotScratch.m12(), rotScratch.m11());
                ez = 0f;
            }
            proxy.worldXRotation = (float) Math.toDegrees(ex);
            proxy.worldZRotation = (float) Math.toDegrees(ey);
            proxy.worldYRotation = (float) Math.toDegrees(ez);
        }

        // flipAngle = 0.001f bypasses WorldItemAtlas cache; rot = -1.0f reads all three world rotation axes.
        WorldItemModelDrawer.renderMain(proxy, sq, sq, (float) wx, (float) wy, (float) wz, 0.001f, -1.0f, false);
        drawn++;
    }

    private static void submitSingleIsoSatellite(
            int cIdx, IsoGridSquare sq,
            double wx, double wy, double wz,
            double yawDeg) {
        if (sq == null) return;
        InventoryItem proxy = ensureIsoSatProxy(cIdx, yawDeg);
        if (proxy == null) return;
        // flipAngle = 0.0f and rot = -1.0f satisfy WorldItemModelDrawer.renderAtlasTexture with fixed bucket yaw.
        WorldItemModelDrawer.renderMain(proxy, sq, sq, (float) wx, (float) wy, (float) wz, 0.0f, -1.0f, false);
        drawn++;
    }

    public static void drawIso() {
        if (ViewpointBridge.state() != 0) return;
        if (hasPendingGround) drainPendingEvents();
        if (!CasingMotion.hasAnyActive() && !anyClusters) return;
        IsoCell cell = IsoWorld.instance == null ? null : IsoWorld.instance.currentCell;
        if (cell == null) return;

        // 1. Active airborne, rolling, and handoff casings.
        if (CasingMotion.hasAnyActive()) {
            for (int i = 0; i < CasingMotion.MAX_SLOTS; i++) {
                if (!CasingMotion.active[i]) continue;
                double alpha = CasingMotion.interpAlpha(i);
                double wx = CasingMotion.renderX(i, alpha);
                double wy = CasingMotion.renderY(i, alpha);
                double wz = CasingMotion.renderZ(i, alpha);
                double ryaw = CasingMotion.lerpAngle(CasingMotion.prevYaw[i], CasingMotion.yaw[i], alpha);
                double rpitch = CasingMotion.phase[i] == CasingMotion.PHASE_AIR
                        ? CasingMotion.lerpAngle(CasingMotion.prevPitch[i], CasingMotion.pitch[i], alpha) : 0.0;
                double rroll = CasingMotion.phase[i] == CasingMotion.PHASE_HANDOFF
                        ? 0.0 : CasingMotion.lerpAngle(CasingMotion.prevRoll[i], CasingMotion.roll[i], alpha);

                IsoGridSquare sq = CasingMotion.sq[i];
                if (sq != null) {
                    int tx = (int) Math.floor(wx);
                    int ty = (int) Math.floor(wy);
                    if (tx != sq.x || ty != sq.y) {
                        IsoGridSquare other = cell.getGridSquare(tx, ty, sq.z);
                        if (other != null) sq = other;
                    }
                }
                submitSingleIso(CasingMotion.calIdx[i], sq, wx, wy, wz, ryaw, rpitch, rroll);
            }
        }

        // 2. Settled floor cluster satellites (TWCount >= 2).
        if (anyClusters) {
            float camX = IsoCamera.frameState.camCharacterX;
            float camY = IsoCamera.frameState.camCharacterY;
            float camZ = IsoCamera.frameState.camCharacterZ;
            for (int k = clusterLen - 1; k >= 0; k--) {
                IsoWorldInventoryObject wobj = clusterObj[k];
                if (!isWorldObjectLive(wobj)) {
                    removeClusterAt(k);
                    continue;
                }
                InventoryItem item = wobj.getItem();
                IsoGridSquare sq = wobj.getSquare();
                double ax = wobj.getWorldPosX();
                double ay = wobj.getWorldPosY();
                double az = wobj.getWorldPosZ();
                double dx = ax - camX;
                double dy = ay - camY;
                if (dx * dx + dy * dy > clusterRangeSq || Math.abs(az - camZ) > 2.5) continue;

                int count = readClusterCount(item);
                if (count < 2) {
                    removeClusterAt(k);
                    continue;
                }
                clusterCount[k] = count;
                int sats = Math.min(count - 1, maxSatellites);
                int s = clusterSeed[k];
                int cIdx = clusterCal[k];
                s = CasingMotion.nextRng(s);
                double baseAngle = CasingMotion.u01(s) * Math.PI * 2.0;
                boolean sloped = sq.HasStairs() || sq.hasSlopedSurface();

                for (int m = 0; m < sats; m++) {
                    s = CasingMotion.nextRng(s);
                    double u1 = CasingMotion.u01(s);
                    s = CasingMotion.nextRng(s);
                    double u2 = CasingMotion.u01(s);
                    double ang = baseAngle + m * GOLDEN_ANGLE + (u1 - 0.5) * 0.45;
                    double radius = 0.045 + 0.175 * Math.sqrt((m + 0.5) / sats) * (0.75 + 0.5 * u1);
                    double sx = clamp(ax + Math.cos(ang) * radius, sq.x + 0.03, sq.x + 0.97);
                    double sy = clamp(ay + Math.sin(ang) * radius, sq.y + 0.03, sq.y + 0.97);
                    double sz = sloped
                            ? sq.getApparentZ((float) clamp(sx - sq.x, 0.001, 0.999), (float) clamp(sy - sq.y, 0.001, 0.999))
                            : ((az > sq.z + 0.02) ? az : CasingMotion.surfaceHeight(sq, sx, sy, az));
                    double syaw = u2 * 360.0;
                    submitSingleIsoSatellite(cIdx, sq, sx, sy, sz, syaw);
                    satelliteDrawn++;
                }
            }
        }
    }

    private static double clamp(double v, double lo, double hi) {
        return v < lo ? lo : (v > hi ? hi : v);
    }

    @Patch(className = "viewpoint.models.Models", methodName = "snapshot", strictMatch = true)
    public static class Air {
        @Patch.OnExit
        public static void exit(@Patch.Argument(0) Object frame) {
            CasingRender.submitViewpoint(frame);
        }
    }
}
