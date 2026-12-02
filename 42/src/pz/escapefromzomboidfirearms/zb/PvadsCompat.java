package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;

import org.lwjgl.util.vector.Matrix4f;

import me.zed_0xff.zombie_buddy.Exposer;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.core.skinnedmodel.animation.AnimationPlayer;
import zombie.core.skinnedmodel.model.Model;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.core.skinnedmodel.model.SkinningData;
import zombie.inventory.InventoryItem;
import zombie.inventory.types.HandWeapon;
import zombie.iso.Vector3;
import zombie.network.GameClient;
import zombie.scripting.objects.ModelScript;

/**
 * Compatibility bridge for Project Viewpoint: Recoil & ADS (Workshop 3812612054, mod id
 * ProjectViewpointADS, package pvads).
 *
 * ProjectViewpointADS poses upper-body and arm bones at the exit of viewpoint.Hooks.skeletonPosed:
 * ADS.align scales nearBodyBones (neck, spine1, spine2, clavicles) to zero when closeClip is active,
 * ADS.raiseHideArms scales armBones to zero during raise transitions, Presence poses arms near walls
 * for every aimed firearm regardless of profile registration, and AimClick hooks right-mouse taps on
 * CharacterInputComponent.isForceAim. When EFZ's own first-person pose and grip IK run immediately
 * afterward at AnimationPlayer.UpdateSkinTransforms, zero-scaled parent and weapon bone matrices have
 * zero determinant and zero column norms, producing NaN skinning transforms, corrupted head-bone eye
 * placement, and non-terminating NaN ray marches in Viewpoint's grid traversal.
 *
 * While the local player holds an EFZ firearm, this bridge keeps PVADS local ADS, hip-spread, physical
 * weapon presence and click-aim disabled and invokes ADS.reset() + Api.clearProfile() so any active
 * PVADS pose, hidden weapon scale, scope overlay, recoil accumulators and wall presence reset cleanly;
 * switching to any non-EFZ firearm hands control back to PVADS's own settings and profile resolver.
 * Remote players holding EFZ firearms are excluded from PVADS remote presence and remote aim maps
 * without affecting remote players who hold non-EFZ firearms. Inert when ProjectViewpointADS is not
 * installed; carries no ZombieBuddy advice.
 */
@Exposer.LuaClass(name="TWPvadsCompat")
public final class PvadsCompat {
    static final String MOD_PREFIX = "EscapeFromZomboidFirearms.";

    public static volatile String status = "unchecked";
    public static volatile boolean qaBypass;
    public static volatile boolean localSuppressed;
    public static volatile long localSuppressions;
    public static volatile long remoteScrubs;
    public static volatile long errors;

    private static volatile boolean detected;
    private static volatile boolean available;

    private static Method apiClearProfile;
    private static Method apiSetWant;
    private static Method apiSetSuspended;
    private static Method apiSetClickAim;
    private static Method apiSetAimAllowed;
    private static Method apiClearAimLock;
    private static Method apiSetSteady;
    private static Method apiSetBipod;

    private static Method adsResetMethod;
    private static Object adsProfileObj;
    private static Field profileValidField;
    private static Object adsSettingsObj;
    private static Field settingsEnabledField;
    private static Field settingsHipSpreadField;
    private static Field adsTField;
    private static Field adsEField;
    private static Field adsESharedField;
    private static Field adsLensUpField;
    private static Field adsRaiseHideField;
    private static Field adsRaisingField;
    private static Field adsOvVisibleField;
    private static Field adsHiddenInstField;

    private static Object presenceConfigObj;
    private static Field presenceEnabledField;
    private static Method presenceResetMethod;
    private static Method presenceAmountMethod;

    private static Field aimClickEnabledField;
    private static Field aimClickLockedField;

    private static Field remoteStatesField;
    private static Field remoteByAnimField;
    private static Field remoteLastKeysField;
    private static Field remoteStatePlayerField;

    private static Field remoteAimByIdField;
    private static Field remoteAimByAnimField;
    private static Field remoteAimStatePlayerField;

    private PvadsCompat() { }

    public static boolean isModWeapon(InventoryItem item) {
        if (!(item instanceof HandWeapon)) {
            return false;
        }
        String fullType = item.getFullType();
        return fullType != null && fullType.startsWith(MOD_PREFIX);
    }

    private static Class<?> findPvadsClass(String name) throws ClassNotFoundException {
        ClassLoader[] loaders = new ClassLoader[] {
            PvadsCompat.class.getClassLoader(),
            ClassLoader.getSystemClassLoader(),
            Thread.currentThread().getContextClassLoader()
        };
        for (ClassLoader loader : loaders) {
            if (loader == null) {
                continue;
            }
            try {
                return Class.forName(name, false, loader);
            } catch (ClassNotFoundException ignored) {
                // Try the next loader before concluding that ProjectViewpointADS is absent.
            }
        }
        throw new ClassNotFoundException(name);
    }

    static synchronized boolean detect() {
        if (detected) {
            return available;
        }
        detected = true;
        Class<?> apiClass;
        try {
            apiClass = findPvadsClass("pvads.Api");
        } catch (ClassNotFoundException missing) {
            status = "absent";
            available = false;
            return false;
        }
        try {
            Class<?> adsClass = findPvadsClass("pvads.ADS");
            Class<?> presenceClass = findPvadsClass("pvads.Presence");
            Class<?> aimClickClass = findPvadsClass("pvads.AimClick");

            apiClearProfile = apiClass.getDeclaredMethod("clearProfile");
            apiClearProfile.setAccessible(true);
            apiSetWant = apiClass.getDeclaredMethod("setWant", Object.class);
            apiSetWant.setAccessible(true);
            apiSetSuspended = apiClass.getDeclaredMethod("setSuspended", Object.class);
            apiSetSuspended.setAccessible(true);
            apiSetClickAim = apiClass.getDeclaredMethod("setClickAim", Object.class);
            apiSetClickAim.setAccessible(true);
            apiSetAimAllowed = apiClass.getDeclaredMethod("setAimAllowed", Object.class, Object.class);
            apiSetAimAllowed.setAccessible(true);
            apiClearAimLock = apiClass.getDeclaredMethod("clearAimLock");
            apiClearAimLock.setAccessible(true);
            apiSetSteady = apiClass.getDeclaredMethod("setSteady", Object.class);
            apiSetSteady.setAccessible(true);
            apiSetBipod = apiClass.getDeclaredMethod("setBipod", Object.class);
            apiSetBipod.setAccessible(true);

            adsResetMethod = adsClass.getDeclaredMethod("reset");
            adsResetMethod.setAccessible(true);

            Field pField = adsClass.getDeclaredField("P");
            pField.setAccessible(true);
            adsProfileObj = pField.get(null);
            profileValidField = adsProfileObj.getClass().getDeclaredField("valid");
            profileValidField.setAccessible(true);

            Field sField = adsClass.getDeclaredField("S");
            sField.setAccessible(true);
            adsSettingsObj = sField.get(null);
            settingsEnabledField = adsSettingsObj.getClass().getDeclaredField("enabled");
            settingsEnabledField.setAccessible(true);
            settingsHipSpreadField = adsSettingsObj.getClass().getDeclaredField("hipSpread");
            settingsHipSpreadField.setAccessible(true);

            adsTField = adsClass.getDeclaredField("t");
            adsTField.setAccessible(true);
            adsEField = adsClass.getDeclaredField("e");
            adsEField.setAccessible(true);
            adsESharedField = adsClass.getDeclaredField("eShared");
            adsESharedField.setAccessible(true);
            adsLensUpField = adsClass.getDeclaredField("lensUp");
            adsLensUpField.setAccessible(true);
            adsRaiseHideField = adsClass.getDeclaredField("raiseHide");
            adsRaiseHideField.setAccessible(true);
            adsRaisingField = adsClass.getDeclaredField("raising");
            adsRaisingField.setAccessible(true);
            adsOvVisibleField = adsClass.getDeclaredField("ovVisible");
            adsOvVisibleField.setAccessible(true);
            adsHiddenInstField = adsClass.getDeclaredField("hiddenInst");
            adsHiddenInstField.setAccessible(true);

            Field cField = presenceClass.getDeclaredField("C");
            cField.setAccessible(true);
            presenceConfigObj = cField.get(null);
            presenceEnabledField = presenceConfigObj.getClass().getDeclaredField("enabled");
            presenceEnabledField.setAccessible(true);
            presenceResetMethod = presenceClass.getDeclaredMethod("reset");
            presenceResetMethod.setAccessible(true);
            presenceAmountMethod = presenceClass.getDeclaredMethod("amount");
            presenceAmountMethod.setAccessible(true);

            aimClickEnabledField = aimClickClass.getDeclaredField("enabled");
            aimClickEnabledField.setAccessible(true);
            aimClickLockedField = aimClickClass.getDeclaredField("locked");
            aimClickLockedField.setAccessible(true);

            try {
                Class<?> remotePresenceClass = findPvadsClass("pvads.RemotePresence");
                Class<?> remoteStateClass = findPvadsClass("pvads.RemotePresence$State");
                remoteStatesField = remotePresenceClass.getDeclaredField("states");
                remoteStatesField.setAccessible(true);
                remoteByAnimField = remotePresenceClass.getDeclaredField("byAnim");
                remoteByAnimField.setAccessible(true);
                remoteLastKeysField = remotePresenceClass.getDeclaredField("lastKeys");
                remoteLastKeysField.setAccessible(true);
                remoteStatePlayerField = remoteStateClass.getDeclaredField("pl");
                remoteStatePlayerField.setAccessible(true);
            } catch (Throwable optionalIgnored) {
                remoteStatesField = null;
                remoteByAnimField = null;
            }

            try {
                Class<?> remoteAimClass = findPvadsClass("pvads.RemoteAim");
                Class<?> remoteAimStateClass = findPvadsClass("pvads.RemoteAim$State");
                remoteAimByIdField = remoteAimClass.getDeclaredField("byId");
                remoteAimByIdField.setAccessible(true);
                remoteAimByAnimField = remoteAimClass.getDeclaredField("byAnim");
                remoteAimByAnimField.setAccessible(true);
                remoteAimStatePlayerField = remoteAimStateClass.getDeclaredField("pl");
                remoteAimStatePlayerField.setAccessible(true);
            } catch (Throwable optionalIgnored) {
                remoteAimByIdField = null;
                remoteAimByAnimField = null;
            }

            available = true;
            status = "on";
            System.out.println("[TWZB] ProjectViewpointADS compatibility active: EFZ firearms yield PVADS ADS, presence and click-aim; non-EFZ firearms stay PVADS-owned");
            return true;
        } catch (Throwable t) {
            available = false;
            status = "lookup failed: " + t;
            System.out.println("[TWZB] ProjectViewpointADS compatibility unavailable (" + status + ")");
            return false;
        }
    }

    /**
     * Synchronizes PVADS Java state for the local player's equipped item.
     * When suppressLocal is true, disables PVADS local ADS, hip-spread, presence and click-aim and
     * invokes ADS.reset() + Api.clearProfile() so any active PVADS state, hidden weapon scale, scope
     * overlay and recoil offsets reset cleanly; when false, marks local suppression off so PVADS's
     * own settings apply.
     */
    public static boolean sync(boolean suppressLocal) {
        if (qaBypass) {
            localSuppressed = false;
            return false;
        }
        if (!available && (!detected && !detect() || !available)) {
            localSuppressed = false;
            return false;
        }
        try {
            if (suppressLocal) {
                boolean needReset = !localSuppressed
                        || settingsEnabledField.getBoolean(adsSettingsObj)
                        || settingsHipSpreadField.getBoolean(adsSettingsObj)
                        || presenceEnabledField.getBoolean(presenceConfigObj)
                        || aimClickEnabledField.getBoolean(null)
                        || aimClickLockedField.getBoolean(null)
                        || profileValidField.getBoolean(adsProfileObj)
                        || adsTField.getFloat(null) > 0f
                        || adsEField.getFloat(null) > 0f
                        || adsESharedField.getFloat(null) > 0f
                        || adsLensUpField.getBoolean(null)
                        || adsRaiseHideField.getBoolean(null)
                        || adsRaisingField.getBoolean(null)
                        || adsOvVisibleField.getBoolean(null)
                        || adsHiddenInstField.get(null) != null;
                if (needReset) {
                    if (!localSuppressed) {
                        localSuppressions++;
                    }
                    localSuppressed = true;
                    settingsEnabledField.setBoolean(adsSettingsObj, false);
                    settingsHipSpreadField.setBoolean(adsSettingsObj, false);
                    presenceEnabledField.setBoolean(presenceConfigObj, false);
                    adsResetMethod.invoke(null);
                    presenceResetMethod.invoke(null);
                    adsRaiseHideField.setBoolean(null, false);
                    adsRaisingField.setBoolean(null, false);
                    adsLensUpField.setBoolean(null, false);
                    adsTField.setFloat(null, 0f);
                    adsEField.setFloat(null, 0f);
                    adsESharedField.setFloat(null, 0f);
                    adsOvVisibleField.setBoolean(null, false);
                    apiSetClickAim.invoke(null, Boolean.FALSE);
                    apiClearAimLock.invoke(null);
                    apiSetAimAllowed.invoke(null, Boolean.FALSE, "EscapeFromZomboidFirearms");
                    apiSetWant.invoke(null, Boolean.FALSE);
                    apiSetSteady.invoke(null, Boolean.FALSE);
                    apiSetBipod.invoke(null, Boolean.FALSE);
                    apiSetSuspended.invoke(null, Boolean.FALSE);
                    apiClearProfile.invoke(null);
                }
            } else {
                localSuppressed = false;
            }
            scrubRemoteInternal();
            return true;
        } catch (Throwable t) {
            errors++;
            return false;
        }
    }

    /** Removes remote players holding EFZ firearms from PVADS RemotePresence and RemoteAim maps. */
    public static int scrubRemote() {
        if (qaBypass || (!available && (!detected && !detect() || !available))) {
            return 0;
        }
        try {
            return scrubRemoteInternal();
        } catch (Throwable t) {
            errors++;
            return 0;
        }
    }

    @SuppressWarnings({"rawtypes", "unchecked"})
    private static int scrubRemoteInternal() throws Exception {
        int removed = 0;
        if (remoteStatesField != null && remoteByAnimField != null && remoteStatePlayerField != null) {
            Map states = (Map) remoteStatesField.get(null);
            if (states != null && !states.isEmpty()) {
                List<Object> dropPlayers = null;
                for (Object key : states.keySet()) {
                    if (key instanceof IsoPlayer player && isModWeapon(player.getPrimaryHandItem())) {
                        if (dropPlayers == null) {
                            dropPlayers = new ArrayList<>(4);
                        }
                        dropPlayers.add(key);
                    }
                }
                if (dropPlayers != null) {
                    for (Object key : dropPlayers) {
                        states.remove(key);
                        removed++;
                    }
                    if (remoteLastKeysField != null) {
                        List lastKeys = (List) remoteLastKeysField.get(null);
                        if (lastKeys != null) {
                            lastKeys.clear();
                        }
                    }
                }
            }
            Map byAnim = (Map) remoteByAnimField.get(null);
            if (byAnim != null && !byAnim.isEmpty()) {
                IdentityHashMap copy = null;
                for (Object entryObj : byAnim.entrySet()) {
                    Map.Entry entry = (Map.Entry) entryObj;
                    Object st = entry.getValue();
                    Object plObj = st != null ? remoteStatePlayerField.get(st) : null;
                    if (plObj instanceof IsoPlayer player && isModWeapon(player.getPrimaryHandItem())) {
                        if (copy == null) {
                            copy = new IdentityHashMap(byAnim);
                        }
                        copy.remove(entry.getKey());
                        removed++;
                    }
                }
                if (copy != null) {
                    remoteByAnimField.set(null, copy);
                }
            }
        }
        if (remoteAimByIdField != null && remoteAimByAnimField != null && remoteAimStatePlayerField != null) {
            Map byId = (Map) remoteAimByIdField.get(null);
            if (byId != null && !byId.isEmpty()) {
                List<Object> dropIds = null;
                for (Object entryObj : byId.entrySet()) {
                    Map.Entry entry = (Map.Entry) entryObj;
                    Object st = entry.getValue();
                    Object plObj = st != null ? remoteAimStatePlayerField.get(st) : null;
                    if (plObj instanceof IsoPlayer player && isModWeapon(player.getPrimaryHandItem())) {
                        if (dropIds == null) {
                            dropIds = new ArrayList<>(4);
                        }
                        dropIds.add(entry.getKey());
                    }
                }
                if (dropIds != null) {
                    for (Object id : dropIds) {
                        byId.remove(id);
                        removed++;
                    }
                }
            }
            Map byAnim = (Map) remoteAimByAnimField.get(null);
            if (byAnim != null && !byAnim.isEmpty()) {
                IdentityHashMap copy = null;
                for (Object entryObj : byAnim.entrySet()) {
                    Map.Entry entry = (Map.Entry) entryObj;
                    Object st = entry.getValue();
                    Object plObj = st != null ? remoteAimStatePlayerField.get(st) : null;
                    if (plObj instanceof IsoPlayer player && isModWeapon(player.getPrimaryHandItem())) {
                        if (copy == null) {
                            copy = new IdentityHashMap(byAnim);
                        }
                        copy.remove(entry.getKey());
                        removed++;
                    }
                }
                if (copy != null) {
                    remoteAimByAnimField.set(null, copy);
                }
            }
        }
        if (removed > 0) {
            remoteScrubs += removed;
        }
        return removed;
    }

    /** True when the remote player with the given online ID currently holds an EFZ firearm. */
    public static boolean isRemoteModWeapon(int onlineId) {
        if (onlineId < 0) {
            return false;
        }
        try {
            if (GameClient.client && GameClient.instance != null) {
                ArrayList<IsoPlayer> players = GameClient.instance.getPlayers();
                if (players != null) {
                    for (int i = 0; i < players.size(); i++) {
                        IsoPlayer p = players.get(i);
                        if (p != null && p.getOnlineID() == onlineId) {
                            return isModWeapon(p.getPrimaryHandItem());
                        }
                    }
                }
            }
            IsoPlayer[] local = IsoPlayer.players;
            if (local != null) {
                for (int i = 1; i < local.length; i++) {
                    IsoPlayer p = local[i];
                    if (p != null && p.getOnlineID() == onlineId) {
                        return isModWeapon(p.getPrimaryHandItem());
                    }
                }
            }
        } catch (Throwable ignored) {
            // Fall through when player tables are mid-transition.
        }
        return false;
    }

    /** QA toggle: true bypasses PVADS suppression so pre-fix behavior can be reproduced in-game. */
    public static void qaSetBypass(boolean bypass) {
        qaBypass = bypass;
        if (bypass) {
            localSuppressed = false;
        }
    }

    /** Diagnostic summary of PVADS compatibility state. */
    public static String stats() {
        if (!detected) {
            detect();
        }
        if (!available) {
            return "status=" + status + " bypass=" + qaBypass + " localSuppressed=" + localSuppressed
                    + " suppressions=" + localSuppressions + " remoteScrubs=" + remoteScrubs + " errors=" + errors;
        }
        try {
            boolean adsEn = settingsEnabledField.getBoolean(adsSettingsObj);
            boolean hipEn = settingsHipSpreadField.getBoolean(adsSettingsObj);
            boolean profValid = profileValidField.getBoolean(adsProfileObj);
            float eVal = adsESharedField.getFloat(null);
            boolean lens = adsLensUpField.getBoolean(null);
            boolean rHide = adsRaiseHideField.getBoolean(null);
            boolean ovVis = adsOvVisibleField.getBoolean(null);
            boolean hidWep = adsHiddenInstField.get(null) != null;
            boolean presEn = presenceEnabledField.getBoolean(presenceConfigObj);
            float presAmt = ((Float) presenceAmountMethod.invoke(null)).floatValue();
            boolean clickEn = aimClickEnabledField.getBoolean(null);
            boolean locked = aimClickLockedField.getBoolean(null);
            return String.format(java.util.Locale.ROOT,
                    "status=%s bypass=%s localSuppressed=%s suppressions=%d remoteScrubs=%d adsEnabled=%s hipSpread=%s"
                            + " profileValid=%s e=%.4f lensUp=%s raiseHide=%s ovVisible=%s hiddenWeapon=%s"
                            + " presenceEnabled=%s presenceAmount=%.4f clickAim=%s aimLocked=%s errors=%d",
                    status, qaBypass, localSuppressed, localSuppressions, remoteScrubs, adsEn, hipEn,
                    profValid, eVal, lens, rHide, ovVis, hidWep, presEn, presAmt, clickEn, locked, errors);
        } catch (Throwable t) {
            return "status=" + status + " readError=" + t + " errors=" + errors;
        }
    }

    private static boolean matrixFinite(Matrix4f m) {
        return Float.isFinite(m.m00) && Float.isFinite(m.m01) && Float.isFinite(m.m02) && Float.isFinite(m.m03)
                && Float.isFinite(m.m10) && Float.isFinite(m.m11) && Float.isFinite(m.m12) && Float.isFinite(m.m13)
                && Float.isFinite(m.m20) && Float.isFinite(m.m21) && Float.isFinite(m.m22) && Float.isFinite(m.m23)
                && Float.isFinite(m.m30) && Float.isFinite(m.m31) && Float.isFinite(m.m32) && Float.isFinite(m.m33);
    }

    private static double det3x3(Matrix4f m) {
        double a00 = m.m00, a01 = m.m01, a02 = m.m02;
        double a10 = m.m10, a11 = m.m11, a12 = m.m12;
        double a20 = m.m20, a21 = m.m21, a22 = m.m22;
        return a00 * (a11 * a22 - a12 * a21)
                - a01 * (a10 * a22 - a12 * a20)
                + a02 * (a10 * a21 - a11 * a20);
    }

    /**
     * Read-only QA audit of a character's live AnimationPlayer model and GPU skinning matrices.
     * Reports any non-finite (NaN/Inf) or zero-determinant (collapsed scale) bone transforms.
     */
    public static String boneAudit(IsoGameCharacter actor) {
        if (actor == null || !actor.hasAnimationPlayer()) {
            return "bones=0 nanModel=0 zeroDetModel=0 nanSkin=0 firstBad=none";
        }
        AnimationPlayer ap = actor.getAnimationPlayer();
        if (ap == null || !ap.isReady()) {
            return "bones=0 nanModel=0 zeroDetModel=0 nanSkin=0 firstBad=none";
        }
        Matrix4f[] model = ap.getSkinTransforms(null);
        SkinningData sd = ap.getSkinningData();
        Matrix4f[] skin = sd != null ? ap.getSkinTransforms(sd) : null;
        HashMap<String, Integer> indices = ap.getSkinningBoneIndices();
        String[] byIndex = null;
        if (indices != null && model != null) {
            byIndex = new String[model.length];
            for (Map.Entry<String, Integer> e : indices.entrySet()) {
                Integer idx = e.getValue();
                if (idx != null && idx >= 0 && idx < byIndex.length) {
                    byIndex[idx] = e.getKey();
                }
            }
        }
        int count = model == null ? 0 : model.length;
        int nanModel = 0, zeroDet = 0, nanSkin = 0;
        String firstBad = "none";
        if (model != null) {
            for (int i = 0; i < model.length; i++) {
                Matrix4f m = model[i];
                if (m == null) {
                    continue;
                }
                if (!matrixFinite(m)) {
                    nanModel++;
                    if ("none".equals(firstBad)) {
                        firstBad = "nanModel:" + (byIndex != null && byIndex[i] != null ? byIndex[i] : ("#" + i));
                    }
                } else if (Math.abs(det3x3(m)) < 1e-6) {
                    zeroDet++;
                    if ("none".equals(firstBad)) {
                        firstBad = "zeroDet:" + (byIndex != null && byIndex[i] != null ? byIndex[i] : ("#" + i));
                    }
                }
            }
        }
        if (skin != null) {
            for (int i = 0; i < skin.length; i++) {
                Matrix4f s = skin[i];
                if (s != null && !matrixFinite(s)) {
                    nanSkin++;
                    if ("none".equals(firstBad)) {
                        firstBad = "nanSkin:" + (byIndex != null && i < byIndex.length && byIndex[i] != null ? byIndex[i] : ("#" + i));
                    }
                }
            }
        }
        return String.format(java.util.Locale.ROOT,
                "bones=%d nanModel=%d zeroDetModel=%d nanSkin=%d firstBad=%s",
                count, nanModel, zeroDet, nanSkin, firstBad);
    }

    /**
     * Read-only QA audit of Bip01_Head world coordinates (works on Lua OnTick without requiring an
     * active ViewpointPass render callback). Detects NaN propagation or torso-collapse head drop.
     */
    public static String headAudit(IsoGameCharacter actor) {
        if (actor == null || !actor.hasAnimationPlayer()) {
            return "head=unavailable headFinite=false hx=0 hy=0 hz=0 relZ=0";
        }
        AnimationPlayer ap = actor.getAnimationPlayer();
        if (ap == null || !ap.isReady()) {
            return "head=unavailable headFinite=false hx=0 hy=0 hz=0 relZ=0";
        }
        HashMap<String, Integer> indices = ap.getSkinningBoneIndices();
        Integer headIdx = indices == null ? null : indices.get("Bip01_Head");
        if (headIdx == null || headIdx < 0) {
            return "head=missing headFinite=false hx=0 hy=0 hz=0 relZ=0";
        }
        Vector3 out = new Vector3();
        Model.boneToWorldCoords(actor, headIdx.intValue(), out);
        boolean finite = Float.isFinite(out.x) && Float.isFinite(out.y) && Float.isFinite(out.z)
                && Math.abs(out.x) < 1e7f && Math.abs(out.y) < 1e7f && Math.abs(out.z) < 1e4f;
        double relZ = finite ? (out.z - actor.getZ()) : Double.NaN;
        return String.format(java.util.Locale.ROOT,
                "head=%.4f,%.4f,%.4f headFinite=%s hx=%.4f hy=%.4f hz=%.4f relZ=%.4f",
                out.x, out.y, out.z, finite, out.x, out.y, out.z, relZ);
    }

    /**
     * Read-only QA inspection of the live ModelInstance currently drawn in the character's primary hand.
     */
    public static String primaryHandModel(IsoGameCharacter actor) {
        if (actor == null) {
            return "handModel=none sub=0 scale=0 parts=";
        }
        ModelInstance m = actor.primaryHandModel;
        if (m == null) {
            return "handModel=none sub=0 scale=0 parts=";
        }
        ModelScript script = m.modelScript;
        String name = script != null ? script.getFullType()
                : (m.model != null && m.model.name != null ? m.model.name : "unknown");
        int subCount = m.sub == null ? 0 : m.sub.size();
        StringBuilder parts = new StringBuilder();
        if (m.sub != null) {
            for (int i = 0; i < subCount; i++) {
                ModelInstance child;
                try {
                    child = m.sub.get(i);
                } catch (IndexOutOfBoundsException ignored) {
                    break;
                }
                if (child == null) {
                    continue;
                }
                ModelScript cs = child.modelScript;
                String cn = cs != null ? cs.getName() : (child.attachmentNameParent != null ? child.attachmentNameParent : "?");
                if (parts.length() > 0) {
                    parts.append(',');
                }
                parts.append(cn);
            }
        }
        return String.format(java.util.Locale.ROOT,
                "handModel=%s sub=%d scale=%.4f parts=%s",
                name, subCount, m.scale, parts.toString());
    }
}
