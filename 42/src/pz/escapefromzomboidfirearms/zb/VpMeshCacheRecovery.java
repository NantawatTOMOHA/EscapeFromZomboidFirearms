package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.IdentityHashMap;
import java.util.Map;
import java.util.PriorityQueue;
import java.util.Set;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.characters.IsoPlayer;
import zombie.inventory.InventoryItem;
import zombie.inventory.types.HandWeapon;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.ModelMesh;

/** On-demand recovery of the current gun in Viewpoint 0.1.7's shared mesh arena. */
public final class VpMeshCacheRecovery {
    private static final String RELEASE = "8d0d5a73227d3ba0724cab076f621435ebaed8ed2c73bfaf7d32a90b0a249e1f";
    private static final int MAX_VICTIMS = 16;
    private static final int MAX_PROBES = 4;
    // Several ModelPass instances (including the scope) can touch the shared cache.
    private static final int RECENT_FRAMES = 3;
    private static final int IDLE_POLL_FRAMES = 8;

    private static Access access;
    private static boolean disabled, pressure;
    private static volatile boolean retiring;
    private static Object probeLayout;
    private static boolean probing;
    private static int requestedSlots;
    private static boolean vertexRequest;
    private static long lastFrame = -1;
    private static int scanFrom, delay;
    private static volatile long probes, batches, victims, completed, exhausted;
    private static volatile String status = "idle";
    private VpMeshCacheRecovery() {}

    private record Candidate(Object key, Object record, long lastUsed) {}

    private static Field field(Class<?> type, String name) throws NoSuchFieldException {
        Field f = type.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    private static Method method(Class<?> type, String name, Class<?>... parameters) throws NoSuchMethodException {
        Method m = type.getDeclaredMethod(name, parameters);
        m.setAccessible(true);
        return m;
    }

    private static final class Access {
        final Field resolved, count, instances, meshes, textures, layout, used, vertexCapacity, indexCapacity, vertices, elements;
        final Class<?> packTexture;
        final Map<?, ?> records;
        final Method get, letGo, enqueue;
        final Object afterRelease;

        Access(Class<?> sources) throws ReflectiveOperationException {
            ClassLoader cl = sources.getClassLoader();
            Class<?> draws = cl.loadClass("viewpoint.render.ModelDraws");
            Class<?> cache = cl.loadClass("viewpoint.render.ModelMeshes");
            Class<?> entry = cl.loadClass("viewpoint.render.ModelMeshes$Held");
            Class<?> arena = cl.loadClass("viewpoint.render.ModelMeshes$Layout");
            Class<?> retirement = cl.loadClass("viewpoint.render.Retirement");
            Class<?> free = cl.loadClass("viewpoint.render.Retirement$Freeable");
            resolved = field(sources, "held");
            count = field(draws, "count");
            instances = field(draws, "instances");
            meshes = field(draws, "meshes");
            textures = field(draws, "textures");
            packTexture = cl.loadClass("viewpoint.render.PackTexture");
            records = (Map<?, ?>) field(cache, "held").get(null);
            layout = field(entry, "layout");
            used = field(entry, "used");
            vertices = field(entry, "vertices");
            elements = field(entry, "elements");
            vertexCapacity = field(arena, "vertexCapacity");
            indexCapacity = field(arena, "indexCapacity");
            get = method(cache, "get", ModelMesh.class, long.class);
            letGo = method(cache, "letGo", entry);
            enqueue = method(retirement, "retireDrawing", free);
            afterRelease = Proxy.newProxyInstance(cl, new Class<?>[]{free}, (proxy, call, args) -> {
                if ("free".equals(call.getName())) {
                    completed++;
                    retiring = false;
                }
                return null;
            });
        }
    }

    /** Called only on a native range allocation refusal, on Viewpoint's GL thread. */
    public static void denied(Object layout, int slots, boolean vertices) {
        if (pressure && !probing) return;
        if (disabled || !ModLua.present()) return;
        if (probing) {
            probeLayout = layout;
            requestedSlots = slots;
            vertexRequest = vertices;
        } else {
            pressure = true;
        }
    }

    static ModelInstance firearm(IsoPlayer player, InventoryItem item, ModelInstance model) {
        return model != null && item instanceof HandWeapon w && ShotOwner.ourWeapon(player, w) ? model : null;
    }

    public static void afterFind(Object sources, Object draws, long frame) {
        if (!pressure || disabled) return;
        pressure = false;
        if (retiring || !ModLua.present() || VpBlend.inPicture()) return;
        int view = ViewpointBridge.state();
        if (view != 1 && view != 2 || OldPointCompat.overhead()) return;
        IsoPlayer p = IsoPlayer.getInstance();
        if (p == null || !p.isLocalPlayer()) return;
        recover(sources, draws, frame, firearm(p, p.getPrimaryHandItem(), p.primaryHandModel),
                firearm(p, p.getSecondaryHandItem(), p.secondaryHandModel));
    }

    /** DrawSources.find has now visited the whole batch; the normal next find retries after GPU retirement. */
    static void recover(Object sources, Object draws, long frame, ModelInstance primary, ModelInstance secondary) {
        if (disabled || retiring || primary == null && secondary == null) return;
        if (frame >= lastFrame && lastFrame >= 0 && frame - lastFrame <= delay) return;
        lastFrame = frame;
        delay = IDLE_POLL_FRAMES;
        try {
            if (access == null) {
                if (!RELEASE.equals(ViewpointBridge.jarSha(sources.getClass()))) {
                    disabled = true;
                    status = "unsupported Viewpoint build";
                    return;
                }
                access = new Access(sources.getClass());
                status = "ready";
            }
            Access a = access;
            Object[] resolved = (Object[]) a.resolved.get(sources);
            ModelMesh[] meshes = (ModelMesh[]) a.meshes.get(draws);
            ModelInstance[] instances = (ModelInstance[]) a.instances.get(draws);
            Object[] textures = (Object[]) a.textures.get(draws);
            int count = a.count.getInt(draws);
            if (count <= 0 || count > meshes.length || count > instances.length || count > resolved.length || count > textures.length) return;
            int attempts = 0;
            int start = Math.floorMod(scanFrom, count);
            for (int step = 0; step < count; step++) {
                int i = (start + step) % count;
                if (resolved[i] != null || meshes[i] == null || !belongs(instances[i], primary, secondary)
                        || a.packTexture.isInstance(textures[i])) continue;
                // A missing draw can also come from a loading VBO or an unsupported vertex format.
                // Observe the actual reason from take() while retrying only this confirmed held mesh.
                probing = true;
                probeLayout = null;
                Object retry;
                try {
                    probes++;
                    retry = a.get.invoke(null, meshes[i], frame);
                } finally {
                    probing = false;
                }
                scanFrom = i + 1;
                if (retry != null) resolved[i] = retry;
                if (probeLayout != null) {
                    Object arena = probeLayout;
                    probeLayout = null;
                    int capacity = (vertexRequest ? a.vertexCapacity : a.indexCapacity).getInt(arena);
                    if (requestedSlots <= capacity && reclaim(a, arena, meshes, count, primary, secondary, frame)) {
                        delay = 0;
                        return;
                    }
                }
                if (++attempts >= MAX_PROBES) break;
            }
        } catch (ReflectiveOperationException | RuntimeException | LinkageError e) {
            disabled = true;
            status = "disabled: " + e;
            System.out.println("[TWZB] Viewpoint mesh recovery " + status);
        }
    }

    private static boolean belongs(ModelInstance instance, ModelInstance primary, ModelInstance secondary) {
        for (int i = 0; instance != null && i < 64; i++, instance = instance.parent) {
            if (instance == primary || instance == secondary) return true;
        }
        return false;
    }

    private static boolean protectTree(ModelInstance node, Set<ModelMesh> active, int depth) {
        if (node == null) return true;
        if (depth == 64) return false;
        if (node.model != null && node.model.mesh != null) active.add(node.model.mesh);
        int n = node.sub.size();
        for (int i = 0; i < n; i++) {
            try {
                if (!protectTree(node.sub.get(i), active, depth + 1)) return false;
            } catch (IndexOutOfBoundsException changingAssembly) {
                return false;
            }
        }
        return n == node.sub.size();
    }

    private static boolean reclaim(Access a, Object arena, ModelMesh[] meshes, int count,
                                   ModelInstance primary, ModelInstance secondary, long frame) throws ReflectiveOperationException {
        Set<ModelMesh> active = Collections.newSetFromMap(new IdentityHashMap<>());
        for (int i = 0; i < count; i++) active.add(meshes[i]);
        if (!protectTree(primary, active, 0) || !protectTree(secondary, active, 0)) return false;
        PriorityQueue<Candidate> oldest = new PriorityQueue<>(MAX_VICTIMS, Comparator.comparingLong(Candidate::lastUsed).reversed());
        for (var e : a.records.entrySet()) {
            if (!(e.getKey() instanceof ModelMesh mesh) || active.contains(mesh)) continue;
            Object held = e.getValue();
            long seen = a.used.getLong(held);
            if (seen > frame - RECENT_FRAMES || a.layout.get(held) != arena) continue;
            if (oldest.size() == MAX_VICTIMS) {
                if (seen >= oldest.element().lastUsed()) continue;
                oldest.remove();
            }
            oldest.add(new Candidate(mesh, held, seen));
        }
        if (oldest.isEmpty()) {
            exhausted++;
            return false;
        }
        var candidates = new ArrayList<>(oldest);
        candidates.sort(Comparator.comparingLong(Candidate::lastUsed));
        long freed = 0;
        for (Candidate c : candidates) {
            if (a.records.remove(c.key(), c.record())) {
                a.letGo.invoke(null, c.record());
                victims++;
                freed += (vertexRequest ? a.vertices : a.elements).getInt(c.record());
                if (freed >= requestedSlots) break;
            }
        }
        // The native queue returns VBO/EBO ranges only once the GPU is finished.
        // Its marker prevents repeated render passes from evicting more while space is in flight.
        retiring = true;
        a.enqueue.invoke(null, a.afterRelease);
        batches++;
        return true;
    }

    public static String info() {
        return "status=" + status + " probes=" + probes + " batches=" + batches + " victims=" + victims
                + " completed=" + completed + " pending=" + retiring + " noVictims=" + exhausted;
    }

    @Patch(className = "viewpoint.render.ModelMeshes", methodName = "take")
    public static final class Take {
        @Patch.OnExit
        public static void exit(@Patch.Argument(0) Object layout, @Patch.Argument(1) int slots,
                                @Patch.Argument(2) boolean vertices, @Patch.Return int result) {
            if (result < 0) VpMeshCacheRecovery.denied(layout, slots, vertices);
        }
    }

    @Patch(className = "viewpoint.render.DrawSources", methodName = "find")
    public static final class Find {
        @Patch.OnExit
        public static void exit(@Patch.This Object sources, @Patch.Argument(0) Object draws, @Patch.Argument(2) long frame) {
            VpMeshCacheRecovery.afterFind(sources, draws, frame);
        }
    }
}
