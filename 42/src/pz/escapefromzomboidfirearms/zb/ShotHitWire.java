package pz.escapefromzomboidfirearms.zb;

import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Base64;
import java.util.List;
import zombie.CombatManager;
import zombie.characters.BodyDamage.BodyPartType;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoPlayer;
import zombie.characters.IsoZombie;
import zombie.characters.animals.IsoAnimal;
import zombie.core.network.ByteBufferWriter;
import zombie.inventory.types.HandWeapon;
import zombie.network.fields.hit.Hit;
import zombie.network.packets.hit.PlayerHitAnimalPacket;
import zombie.network.packets.hit.PlayerHitPlayerPacket;
import zombie.network.packets.hit.PlayerHitZombiePacket;

/** The wire of a live shot's results that the other clients replay (ShotOwner.netHit -> ShotReplay, netMark ->
 * ImpactMarks.remote). Moved byte for byte from the server module (hostauth, docs/pending/HOST_CLIENT_AUTHORITY_RU.md):
 * the dedicated server's flight encodes with it (ShotServerReplication, ShotServerLive.mark), and so does the shooter's
 * client on a server without the mod's Java, whose server Lua relays the payloads it accepted.
 */
public final class ShotHitWire {
    public static final int ZOMBIE=0, PLAYER=1, ANIMAL=2, MAX_BYTES=8192;
    private ShotHitWire() { }

    /** The native hit fields of one contact: the damage, PZ's range multiplier, the target's hit force and direction
     * after its Hit, the head (Head, Neck) or legs part. In 42.22 Hit carries the native Hit return value; its client
     * builds HitDamageData(hitDamage, 1, false, false), so range is already accounted for by the original native call. */
    public static Hit fields(float applied,IsoGameCharacter target,int bodyPart) {
        boolean head=bodyPart==BodyPartType.ToIndex(BodyPartType.Head) || bodyPart==BodyPartType.ToIndex(BodyPartType.Neck);
        boolean legs=bodyPart>=BodyPartType.ToIndex(BodyPartType.UpperLeg_L);
        Hit hit=new Hit();
        hit.set(target.getHitForce(),target.getHitDir().x,target.getHitDir().y,
                new CombatManager.HitData((byte)(head?1:0),!head && legs,false,false,true),false,applied);
        return hit;
    }
    /** The part of a zombie a round struck, for the clients: the native packet only says head or legs. Real Limbs pushes a
     * body from it (ShotReplay). pointU: the struck point's height against the muzzle, scene units. pellet: the same value
     * for two contacts of one pellet (no second push), on one game only. killed: this hit killed it, and a server holds the
     * death for this message (ShotDeathHold). */
    public record HitPart(int ragdollPart,int bodyPart,float pointU,boolean pointKnown,long pellet,boolean killed) { }
    /** Tail layout, at the very end of a payload: ragdollPart (byte), bodyPart (byte), pointU (float), flags (byte, bit 0: point
     * known, bit 1: pellet known, bit 2: killed), version (byte, 1), "RLHP"; with bit 1 the pellet (long) stands right before them. The
     * native parse reads its fields in order and never looks past them, so a game without a reader ignores it. */
    public static final int TAIL_BYTES=12, TAIL_VERSION=1;
    /** A storey in scene units, as ViewpointBridge.LEVEL (no Viewpoint on a server). */
    public static final double LEVEL=2.4494897;
    private static final int POINT_KNOWN=1, PELLET_KNOWN=2, KILLED=4;
    public static HitPart part(ShotSnapshot shot,ShotSnapshot.Contact contact) {
        return part(shot,contact,false);
    }
    public static HitPart part(ShotSnapshot shot,ShotSnapshot.Contact contact,boolean killed) {
        float u=0f;
        boolean known=false;
        if (shot.pose()!=null && contact.point()!=null) {
            u=(float)(shot.pose().muzzlePz().offset(contact.point()).z()*LEVEL);
            known=Float.isFinite(u);
        }
        return new HitPart(contact.ragdollPart(),contact.bodyPart(),known?u:0f,known,contact.key().pellet().hashCode(),killed);
    }
    /** Pure: the bytes of a payload with the tail on. */
    public static byte[] withPart(byte[] payload,HitPart part) {
        ByteBuffer out=ByteBuffer.allocate(payload.length+Long.BYTES+TAIL_BYTES);
        out.put(payload).putLong(part.pellet());
        out.put((byte)part.ragdollPart()).put((byte)part.bodyPart()).putFloat(part.pointU());
        out.put((byte)((part.pointKnown()?POINT_KNOWN:0)|PELLET_KNOWN|(part.killed()?KILLED:0))).put((byte)TAIL_VERSION);
        out.put((byte)'R').put((byte)'L').put((byte)'H').put((byte)'P');
        return Arrays.copyOf(out.array(),out.position());
    }
    /** Pure: the tail of a payload, or null (a payload of an older server, or of a hit with no contact). */
    public static HitPart partOf(byte[] payload) {
        int at=payload.length-TAIL_BYTES;
        if (at<3 || payload[at+8]!='R' || payload[at+9]!='L' || payload[at+10]!='H' || payload[at+11]!='P' || payload[at+7]!=TAIL_VERSION) return null;
        ByteBuffer in=ByteBuffer.wrap(payload);
        int flags=payload[at+6];
        long pellet=(flags&PELLET_KNOWN)!=0 && at>=3+Long.BYTES?in.getLong(at-Long.BYTES):0L;
        return new HitPart(payload[at],payload[at+1],in.getFloat(at+2),(flags&POINT_KNOWN)!=0,pellet,(flags&KILLED)!=0);
    }
    /** The same with the part the round struck, on a zombie's payload. */
    public static String hit(IsoPlayer shooter,HandWeapon weapon,IsoGameCharacter target,int targetId,Hit hit,HitPart part) {
        String payload=hit(shooter,weapon,target,targetId,hit);
        if (payload==null || part==null || !(target instanceof IsoZombie)) return payload;
        return Base64.getEncoder().encodeToString(withPart(Base64.getDecoder().decode(payload),part));
    }
    /** Payload: kind byte (0 zombie, 1 player, 2 animal) + the target's online ID before the hit (short) + the native
     * packet's write(), Base64. Null for any other target. An animal (an IsoPlayer in B42) goes as vanilla's
     * PlayerHitAnimalPacket. */
    public static String hit(IsoPlayer shooter,HandWeapon weapon,IsoGameCharacter target,int targetId,Hit hit) {
        ByteBuffer buffer=ByteBuffer.allocate(MAX_BYTES);
        buffer.put((byte)(target instanceof IsoAnimal?ANIMAL:target instanceof IsoZombie?ZOMBIE:PLAYER));
        buffer.putShort((short)targetId);
        ByteBufferWriter writer=new ByteBufferWriter(buffer);
        if (target instanceof IsoAnimal animal) {
            PlayerHitAnimalPacket packet=new PlayerHitAnimalPacket();
            packet.set(shooter,weapon,new CombatManager.TargetHitList(animal,List.of(hit)),List.of());
            packet.write(writer);
        } else if (target instanceof IsoZombie zombie) {
            PlayerHitZombiePacket packet=new PlayerHitZombiePacket();
            packet.set(shooter,weapon,new CombatManager.TargetHitList(zombie,List.of(hit)),List.of());
            packet.write(writer);
        } else if (target instanceof IsoPlayer victim) {
            PlayerHitPlayerPacket packet=new PlayerHitPlayerPacket();
            packet.set(shooter,weapon,new CombatManager.TargetHitList(victim,List.of(hit)),List.of());
            packet.write(writer);
        } else return null;
        return Base64.getEncoder().encodeToString(Arrays.copyOf(buffer.array(),buffer.position()));
    }
    /** One world/vehicle contact of a flight for every client's ImpactMarks.remote: the shot's muzzle, the contact in
     * its metric frame, its outcome and the sprite of the struck object. Null for a character or unloaded contact. */
    public static String mark(ShotSnapshot shot,ShotPenetration.Diagnostic event,Object struck) throws java.io.IOException {
        var c=event.contact();
        if (c.kind()==ShotSnapshot.TargetKind.CHARACTER || c.kind()==ShotSnapshot.TargetKind.UNLOADED) return null;
        var buffer=new java.io.ByteArrayOutputStream();
        try (var out=new java.io.DataOutputStream(buffer)) {
            var m=shot.pose().muzzlePz();out.writeDouble(m.x());out.writeDouble(m.y());out.writeDouble(m.z());
            out.writeByte(c.kind().ordinal());
            for (var v:new TarkovBallistics.Vec3[]{c.point(),c.normal(),event.incomingDirection()}) {
                out.writeFloat(v.x());out.writeFloat(v.y());out.writeFloat(v.z());
            }
            out.writeBoolean(c.forwardHit());out.writeUTF(c.material());out.writeUTF(event.outcome());
            var k=c.key();var id=k.pellet().shot();
            out.writeUTF(id.shooter()+"/"+id.epochText()+"/"+id.sequenceText()+"/"+k.pellet().index()+"/"+k.contactOrdinal());
            out.writeLong(shot.seed()^((long)k.pellet().index()<<32)^k.contactOrdinal());
            String sprite=struck instanceof zombie.iso.IsoObject o?o.getSpriteName():null;
            out.writeUTF(sprite==null?"":sprite);
        }
        return Base64.getEncoder().encodeToString(buffer.toByteArray());
    }
}
