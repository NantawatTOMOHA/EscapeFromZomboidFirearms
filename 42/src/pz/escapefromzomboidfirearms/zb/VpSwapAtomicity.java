package pz.escapefromzomboidfirearms.zb;

import java.lang.invoke.MethodHandle;
import java.lang.invoke.MethodHandles;
import java.lang.invoke.MethodType;
import java.lang.reflect.Method;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Set;
import java.util.function.Predicate;

import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.core.skinnedmodel.model.Model;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.ModelInstanceRenderData;
import zombie.core.skinnedmodel.model.ModelMesh;
import zombie.core.skinnedmodel.model.ModelSlotRenderData;

/**
 * Atomic model-swap guard around Viewpoint's ModelCapture.capture.
 *
 * Viewpoint checks every entry of slotData.modelData with drawable() before adding any
 * record to SceneData.models; a single unready newly attached child (magazine, shell,
 * pool copy, bipod) causes capture() to return false and drop the entire character body
 * and weapon for that frame. When the root body entry is drawable, temporarily exclude
 * only unready child entries (and their descendants) for the duration of capture(), then
 * restore them on exit so ModelSlotRenderData.postRender() releases every pooled instance.
 */
public final class VpSwapAtomicity {
    static final String[][] MEMBERS = {
        {"viewpoint.render.ModelDraws", "refused", "(Lzombie/core/skinnedmodel/model/ModelMesh;)Z", "static"},
    };

    public static volatile boolean enabled = true;
    public static volatile long filteredSlots, filteredChildren, localIncomplete;
    public static volatile String lastDetail = "none";

    private static volatile boolean checked, ready;
    private static MethodHandle meshRefused;
    private static int diagLogs;

    public record SavedEntry(int index, ModelInstanceRenderData entry) { }

    private static final class Frame {
        final ModelSlotRenderData slot;
        final List<SavedEntry> saved;
        Frame(ModelSlotRenderData slot, List<SavedEntry> saved) {
            this.slot = slot;
            this.saved = saved;
        }
    }

    private static final ThreadLocal<Deque<Frame>> ACTIVE = ThreadLocal.withInitial(ArrayDeque::new);

    private VpSwapAtomicity() { }

    private static synchronized void detect() {
        if (checked) return;
        checked = true;
        if (!ViewpointBridge.detect()) return;
        try {
            Method m = (Method) ViewpointBridge.resolve(MEMBERS[0], VpSwapAtomicity.class.getClassLoader());
            if (m != null) {
                meshRefused = MethodHandles.lookup().unreflect(m)
                        .asType(MethodType.methodType(boolean.class, ModelMesh.class));
                ready = true;
            }
        } catch (Throwable ignored) {
            ready = false;
        }
    }

    private static boolean refused(ModelMesh mesh) {
        if (!checked) detect();
        MethodHandle h = ready ? meshRefused : null;
        if (h == null) return false;
        try {
            return (boolean) h.invokeExact(mesh);
        } catch (Throwable t) {
            return false;
        }
    }

    static boolean drawable(ModelInstanceRenderData d) {
        if (d == null) return false;
        Model m = d.model;
        if (m == null) return false;
        ModelMesh mesh = m.mesh;
        if (mesh == null || mesh.vb == null || !mesh.isReady() || refused(mesh)) return false;
        return m.isStatic || (d.matrixPalette != null && d.matrixPalette.limit() >= 16);
    }

    private static String unreadyReason(ModelInstanceRenderData d) {
        if (d == null) return "null-data";
        String script = d.modelInstance != null && d.modelInstance.modelScript != null
                ? d.modelInstance.modelScript.getName() : "?";
        if (d.model == null) return script + ":model=null";
        ModelMesh mesh = d.model.mesh;
        if (mesh == null) return script + ":mesh=null";
        if (mesh.vb == null) return script + ":vb=null";
        if (!mesh.isReady()) return script + ":meshNotReady";
        if (refused(mesh)) return script + ":refused";
        if (!d.model.isStatic && (d.matrixPalette == null || d.matrixPalette.limit() < 16)) {
            return script + ":palette=" + (d.matrixPalette == null ? -1 : d.matrixPalette.limit());
        }
        return script + ":ok";
    }

    /**
     * Pure helper: when the root (index 0) satisfies predicate isDrawable, removes every child entry
     * (index >= 1) that is not drawable or descends from an excluded entry, appending (originalIndex, entry)
     * pairs in ascending index order into savedOut. Returns the number of removed child entries.
     */
    public static int filterUnreadyChildren(List<ModelInstanceRenderData> data, List<SavedEntry> savedOut,
                                            Predicate<ModelInstanceRenderData> isDrawable) {
        if (data == null || data.size() <= 1) return 0;
        if (!isDrawable.test(data.get(0))) return 0;
        Set<ModelInstance> excluded = null;
        for (int i = 1; i < data.size(); i++) {
            ModelInstanceRenderData d = data.get(i);
            boolean parentExcluded = excluded != null && d != null && d.parent != null
                    && d.parent.modelInstance != null && excluded.contains(d.parent.modelInstance);
            if (parentExcluded || !isDrawable.test(d)) {
                savedOut.add(new SavedEntry(i, d));
                if (d != null && d.modelInstance != null) {
                    if (excluded == null) excluded = Collections.newSetFromMap(new IdentityHashMap<>());
                    excluded.add(d.modelInstance);
                }
            }
        }
        if (savedOut.isEmpty()) return 0;
        for (int k = savedOut.size() - 1; k >= 0; k--) {
            data.remove(savedOut.get(k).index());
        }
        return savedOut.size();
    }

    /** Restores entries removed by filterUnreadyChildren in ascending original index order. */
    public static void restoreChildren(List<ModelInstanceRenderData> data, List<SavedEntry> saved) {
        if (data == null || saved == null || saved.isEmpty()) return;
        for (int k = 0; k < saved.size(); k++) {
            SavedEntry s = saved.get(k);
            int idx = Math.min(s.index(), data.size());
            data.add(idx, s.entry());
        }
    }

    /** Called from ShadowPose.Capture.enter (public for advice cross-package access). */
    public static void enter(ModelSlotRenderData slotData, IsoGameCharacter character) {
        if (!enabled || !ModLua.present() || slotData == null || slotData.modelData == null || slotData.modelData.size() <= 1) {
            return;
        }
        List<SavedEntry> saved = new ArrayList<>(4);
        int removed = filterUnreadyChildren(slotData.modelData, saved, VpSwapAtomicity::drawable);
        if (removed > 0) {
            ACTIVE.get().push(new Frame(slotData, saved));
            filteredSlots++;
            filteredChildren += removed;
            if (character == IsoPlayer.getInstance()) {
                String detail = unreadyReason(saved.get(0).entry());
                lastDetail = detail;
                if (diagLogs < 8) {
                    diagLogs++;
                    System.out.println("[TWZB] VpSwapAtomicity filtered " + removed + " unready child(ren): " + detail);
                }
            }
        }
    }

    /** Called from ShadowPose.Capture.exit (public for advice cross-package access). */
    public static void exit(ModelSlotRenderData slotData, IsoGameCharacter character, boolean completed) {
        Deque<Frame> stack = ACTIVE.get();
        if (!stack.isEmpty() && stack.peek().slot == slotData) {
            Frame f = stack.pop();
            restoreChildren(slotData.modelData, f.saved);
        }
        if (!completed && character != null && character == IsoPlayer.getInstance() && ModLua.present()) {
            localIncomplete++;
            if (diagLogs < 8) {
                diagLogs++;
                int sz = slotData == null || slotData.modelData == null ? -1 : slotData.modelData.size();
                String root = sz > 0 ? unreadyReason(slotData.modelData.get(0)) : "empty";
                System.out.println("[TWZB] VpSwapAtomicity local capture incomplete: size=" + sz + " root=" + root);
            }
        }
    }

    public static String info() {
        return "enabled=" + enabled + " filteredSlots=" + filteredSlots + " filteredChildren=" + filteredChildren
                + " localIncomplete=" + localIncomplete + " last=" + lastDetail;
    }
}
