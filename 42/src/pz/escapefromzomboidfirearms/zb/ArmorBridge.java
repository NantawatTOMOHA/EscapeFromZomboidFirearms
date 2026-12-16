package pz.escapefromzomboidfirearms.zb;

import java.lang.invoke.MethodHandle;
import java.lang.invoke.MethodType;
import zombie.characters.IsoGameCharacter;
import se.krka.kahlua.vm.KahluaTable;
import java.util.Set;
import java.util.concurrent.atomic.AtomicLong;

/** Optional character-hit listener. The immutable projectile belongs to the contact, including children after fragmentation. */
public final class ArmorBridge {
    private ArmorBridge() {}
    public static final MethodType HIT = MethodType.methodType(float[].class,
            IsoGameCharacter.class, int.class, Object.class, float.class);
    private static volatile MethodHandle handler;
    private static final ThreadLocal<TarkovPenetrationData> rules=new ThreadLocal<>();
    private static final AtomicLong evaluated=new AtomicLong();
    public static long resolvedLayers() { return evaluated.get(); }

    public static void register(MethodHandle consumer) {
        if (consumer!=null && !consumer.type().equals(HIT)) throw new IllegalArgumentException("Unexpected armor hit signature");
        handler=consumer;
    }
    public static float[] resolve(IsoGameCharacter victim, ShotSnapshot.Contact contact) {
        var current=handler;
        if(current==null || contact.effect()==null || contact.effect().armor()==null) return null;
        var hit=contact.effect().armor();
        if(!(hit.projectile() instanceof TarkovPenetration.Projectile)) return null;
        var previous=rules.get();
        if(hit.rules() instanceof TarkovPenetrationData data) rules.set(data); else rules.remove();
        try {
            return (float[])current.invokeExact(victim,contact.bodyPart(),hit.projectile(),hit.angle());
        } catch(RuntimeException | Error ex) { throw ex; }
          catch(Throwable ex) { throw new IllegalStateException("Armor hit handler failed",ex); }
        finally { if(previous!=null) rules.set(previous); else rules.remove(); }
    }

    private static float number(KahluaTable row,String key,float fallback) {
        return row!=null && row.rawget(key) instanceof Number n ? n.floatValue() : fallback;
    }
    /** Delegate matched equipment layers to the owning game's existing contact evaluator. */
    public static float[] evaluateLayer(Object projectile,KahluaTable template,KahluaTable bounce,float current,
            boolean backed,boolean plate,float incomingDamage,float incomingPower,float angle) {
        var data=rules.get();
        if(data==null || !(projectile instanceof TarkovPenetration.Projectile src)) return null;
        var shot=new TarkovPenetration.Projectile(src.ammo(),src.origin(),src.velocity(),src.initialSpeed(),incomingDamage,
                incomingPower,src.obstacleChance(),src.ricochetChance(),src.fragmentationChance(),src.deviationBudget(),
                src.seed(),src.ricochets(),src.generation(),src.randoms());
        var surface=new TarkovPenetration.ArmorRicochet(number(bounce,"x",0),number(bounce,"y",0),number(bounce,"z",90));
        float templateMax=number(template,"maxDurability",number(template,"durability",0));
        var layer=new TarkovPenetration.Armor(String.valueOf(template.rawget("tpl")),(int)number(template,"armorClass",0),
                Math.min(current,templateMax),templateMax,String.valueOf(template.rawget("armorMaterial")),
                Set.of("equipped"),number(template,"bluntThroughput",0),false,0,backed,1,plate,surface);
        float roll=src.randoms().uniform(src.seed());
        boolean deflected=roll<TarkovPenetration.armorRicochetProbability(angle,surface);
        var result=TarkovPenetration.armorHit(data,shot,layer,"equipped",deflected,roll);
        evaluated.incrementAndGet();
        boolean passed=result.decision()==TarkovPenetration.ArmorDecision.PENETRATED ||
                result.decision()==TarkovPenetration.ArmorDecision.BYPASS;
        // The plate collider's own injury is zero on passage; carry its coefficient into the next damage volume.
        float nextDamage=passed && plate?incomingDamage*result.coefficient():result.damage();
        return new float[]{nextDamage,result.penetration(),result.appliedWear(),passed?1:0,deflected?1:0};
    }
}
