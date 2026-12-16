package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.HashMap;
import java.util.List;
import zombie.Lua.LuaManager;
import zombie.characters.IsoGameCharacter;
import zombie.characters.IsoZombie;
import zombie.inventory.types.HandWeapon;
import pz.escapefromzomboidfirearms.zb.ShotSnapshot.Contact;
import pz.escapefromzomboidfirearms.zb.ShotSnapshot.ImpactKey;
import pz.escapefromzomboidfirearms.zb.TarkovBallistics.Vec3;

/** Confirmed single-player impacts for Visceral's existing ballistic wound renderer.
 * Its ordinary Viewpoint shot has already ended by the time an EFZ flight hits. */
final class ShotVisceral {
    private ShotVisceral() {}

    private static Api api;
    private static boolean unavailable;

    static void confirmed(ShotOwner.FlightBatch flight, List<Contact> contacts, List<ImpactKey> applied) {
        if (flight == null || !flight.scope.owned || !(flight.scope.actor instanceof IsoGameCharacter shooter)
                || !(flight.scope.weapon instanceof HandWeapon weapon) || unavailable) return;
        try {
            if (LuaManager.env == null || LuaManager.env.rawget("Visceral") == null) return;
            if (api == null) api = new Api();
            if (!(boolean) api.enabled.invoke(null)) return;
            // Visceral accepts 64 rays per call and groups shotgun pellets by struck zombie.
            List<Object> rounds = new ArrayList<>();
            for (ImpactKey key : applied) {
                for (Contact c : contacts) {
                    if (!c.key().equals(key) || c.kind() != ShotSnapshot.TargetKind.CHARACTER
                            || !(ShotOwner.targetObject(key.target()) instanceof IsoZombie zombie)) continue;
                    if (flight.woundedPellets == null) flight.woundedPellets = new HashMap<>();
                    BitSet seen = flight.woundedPellets.computeIfAbsent(key.target(), ignored -> new BitSet());
                    int pellet = key.pellet().index();
                    if (seen.get(pellet)) break;
                    seen.set(pellet);
                    Vec3 direction = flight.shot.pelletDirections().get(pellet);
                    for (var diagnostic : flight.currentDiagnostics) {
                        if (diagnostic.contact().key().equals(key)) {
                            direction = diagnostic.incomingDirection();
                            break;
                        }
                    }
                    rounds.add(api.round(flight.shot, c, direction, zombie));
                    if (rounds.size() == 64) {
                        api.ballistic.invoke(null, shooter, weapon, rounds);
                        rounds.clear();
                    }
                    break;
                }
            }
            if (!rounds.isEmpty()) api.ballistic.invoke(null, shooter, weapon, rounds);
        } catch (ReflectiveOperationException | RuntimeException | LinkageError error) {
            unavailable = true;
            System.out.println("[TW-SHOT] Visceral wound integration unavailable: " + error);
        }
    }

    private static final class Api {
        final Constructor<?> constructor;
        final Method enabled, ballistic;
        final Field zombie, part, x, y, up, wx, wy, wUp, ox, oy, oUp;

        Api() throws ReflectiveOperationException {
            Class<?> round = Class.forName("zombiechunking.TrueBallistics$Round");
            constructor = round.getDeclaredConstructor();
            constructor.setAccessible(true);
            enabled = Class.forName("zombiechunking.ChunkLua").getMethod("isEnabled");
            ballistic = Class.forName("zombiechunking.ShotWounds").getDeclaredMethod("ballistic",
                    IsoGameCharacter.class, HandWeapon.class, List.class);
            ballistic.setAccessible(true);
            zombie = field(round, "zombie"); part = field(round, "part");
            x = field(round, "x"); y = field(round, "y"); up = field(round, "up");
            wx = field(round, "wx"); wy = field(round, "wy"); wUp = field(round, "wUp");
            ox = field(round, "ox"); oy = field(round, "oy"); oUp = field(round, "oUp");
        }

        private static Field field(Class<?> type, String name) throws NoSuchFieldException {
            Field f = type.getDeclaredField(name);
            f.setAccessible(true);
            return f;
        }

        Object round(ShotSnapshot shot, Contact c, Vec3 direction, IsoZombie target) throws ReflectiveOperationException {
            Object r = constructor.newInstance();
            var muzzle = shot.pose().muzzlePz();
            var point = muzzle.offset(c.point());
            // The adapter uses tiles for all axes, including height. PZ stores z in floors.
            double tilesPerFloor = TarkovBallistics.METRES_PER_LEVEL / TarkovBallistics.METRES_PER_CELL;
            zombie.set(r, target); part.setInt(r, c.ragdollPart());
            x.setDouble(r, point.x()); y.setDouble(r, point.y()); up.setDouble(r, point.z() * tilesPerFloor);
            wx.setDouble(r, direction.x()); wy.setDouble(r, direction.z()); wUp.setDouble(r, direction.y());
            ox.setDouble(r, muzzle.x()); oy.setDouble(r, muzzle.y()); oUp.setDouble(r, muzzle.z() * tilesPerFloor);
            return r;
        }
    }
}
