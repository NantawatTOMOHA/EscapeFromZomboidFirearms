package pz.escapefromzomboidfirearms.zb;

import java.util.ArrayDeque;
import java.util.Objects;
import se.krka.kahlua.vm.KahluaTable;
import zombie.Lua.LuaManager;
import zombie.characters.BodyDamage.BodyPartType;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoZombie;
import zombie.inventory.types.HandWeapon;

/** One accepted EFZ ranged contact's anatomical argument for Bandits' combat event.
 * PZ already calculated armour from the physical ragdoll group; IsoZombie.Hit otherwise
 * rolls a second unrelated torso/head for OnHitZombie. No damage is applied here.
 */
public final class ShotNpcHitPart implements AutoCloseable {
    private static final ThreadLocal<ArrayDeque<ShotNpcHitPart>> STACK=new ThreadLocal<>();
    private final Object target,weapon;
    private final int part;
    private final Thread owner=Thread.currentThread();
    private boolean used,closed;

    ShotNpcHitPart(Object target,Object weapon,int part) {
        this.target=Objects.requireNonNull(target);this.weapon=Objects.requireNonNull(weapon);
        if (part<0 || part>=BodyPartType.ToIndex(BodyPartType.MAX)) throw new IllegalArgumentException("Unknown NPC hit part");
        this.part=part;
        ArrayDeque<ShotNpcHitPart> stack=STACK.get();
        if (stack==null) { stack=new ArrayDeque<>();STACK.set(stack); }
        stack.push(this);
    }
    /** BanditUpdate marks a client's dressed NPC. The dedicated server instead
     * keeps its exact actor brain in BanditGMD's existing clusters. A standalone
     * ModData.brain of another mod is not a Bandits identity.
     */
    static boolean bandit(IsoZombie target) {
        if (target.getVariableBoolean("Bandit")) return true;
        return clustered(target);
    }
    private static boolean brain(Object value,long expected) {
        if (!(value instanceof KahluaTable brain)) return false;
        Object cid=brain.rawget("cid");
        return brain.rawget("id") instanceof Number id && id.doubleValue()==expected
                && cid instanceof String && cid.equals(brain.rawget("clan"))
                && brain.rawget("weapons") instanceof KahluaTable && brain.rawget("tasks") instanceof KahluaTable;
    }
    /** Read-only equivalent of GetBanditClusterData(BanditUtils.GetZombieID(target)).
     * BanditGMD supplies the cluster count at runtime. GetZombieID clears bit 16 of
     * the persistent outfit ID (the fallen-hat flag). No Lua function is invoked,
     * no data is created and an unknown/incomplete contract stays outside the scope.
     */
    private static boolean clustered(IsoZombie target) {
        KahluaTable env=LuaManager.env;
        if (env==null || !(env.rawget("BanditClusters") instanceof KahluaTable clusters)
                || !(env.rawget("BanditClusterCount") instanceof Number count)) return false;
        double size=count.doubleValue();
        if (!Double.isFinite(size) || size<1 || size>Integer.MAX_VALUE || size!=Math.rint(size)) return false;
        long id=((long)target.getPersistentOutfitID()) & ~(1L<<15);
        Object value=clusters.rawget((double)(Math.abs(id)%(long)size));
        return value instanceof KahluaTable cluster && brain(cluster.rawget((double)id),id);
    }
    public static ShotNpcHitPart begin(IsoGameCharacter target,Object weapon,int part) {
        if (!(target instanceof IsoZombie zombie) || !(weapon instanceof HandWeapon ranged) || !ranged.isRanged()
                || part<0 || part>=BodyPartType.ToIndex(BodyPartType.MAX) || !bandit(zombie)) return null;
        return new ShotNpcHitPart(target,weapon,part);
    }
    /** Other events, actors, weapons and nested callbacks keep their own argument. */
    public static int eventPart(String event,Object target,Object weapon,int original) {
        ArrayDeque<ShotNpcHitPart> stack=STACK.get();ShotNpcHitPart scope=stack==null?null:stack.peek();
        if (scope==null) return original;
        if (!"OnHitZombie".equals(event) || scope.used || scope.target!=target || scope.weapon!=weapon) return original;
        scope.used=true;return scope.part;
    }
    @Override public void close() {
        ArrayDeque<ShotNpcHitPart> stack=STACK.get();
        if (closed || Thread.currentThread()!=owner || stack==null || stack.peek()!=this) throw new IllegalStateException("NPC hit scope order/thread");
        stack.pop();closed=true;if (stack.isEmpty()) STACK.remove();
    }
}
