package pz.escapefromzomboidfirearms.zb;

import java.util.List;

/** Rigid indexing about the line through the chamber ring, expressed in the carrier's bind frame. */
final class CylinderMotion {
    private final int capacity;
    private final MovingWeaponPartsData.Node drum, hinge, extractor;
    private long worldAt = Long.MIN_VALUE;
    private double[] drumLocal, extractorLocal;
    private boolean settled;
    private final double[] axis, center;
    private double start, end, duration;
    private long began, cachedAt = Long.MIN_VALUE;
    private double[] cached;
    boolean moving;
    double progress = 1;

    private CylinderMotion(int capacity, double[] axis, double[] center, MovingWeaponPartsData.Node drum,
                           MovingWeaponPartsData.Node hinge, MovingWeaponPartsData.Node extractor) {
        this.drum = drum;
        this.hinge = hinge;
        this.extractor = extractor;
        this.capacity = capacity;
        this.axis = axis;
        this.center = center;
    }

    static CylinderMotion from(MovingWeaponPartsData.Weapon weapon, int capacity) {
        var carrier = weapon.nodes().get("mod_magazine");
        if (carrier == null) return null;
        List<double[]> chambers = weapon.nodes().values().stream()
                .filter(n -> n.name().startsWith("patron_in_weapon_"))
                .sorted(java.util.Comparator.comparing(MovingWeaponPartsData.Node::name))
                .map(n -> GripIK.point(carrier.inverseBind(), n.bind()[3], n.bind()[7], n.bind()[11])).toList();
        if (chambers.size() != capacity) return null;
        double[] center = new double[3];
        for (var point : chambers) for (int i = 0; i < 3; i++) center[i] += point[i] / capacity;
        // Indexing brings the next numbered chamber into the seat occupied by the first.
        double[] axis = GripIK.cross(GripIK.sub(chambers.get(1), center), GripIK.sub(chambers.get(0), center));
        if (GripIK.norm(axis) < 1e-8) return null;
        var spec = MovingWeaponParts.cylinderHinge(weapon.key());
        var extractor = weapon.nodes().get("weapon_extractor");
        if (extractor == null) extractor = weapon.nodes().get("weapon_cylinder_extractor");
        return new CylinderMotion(capacity, GripIK.normalize(axis), center, carrier, weapon.nodes().get(spec), extractor);
    }

    void seat(int step) {
        start = end = step;
        progress = 1;
        moving = false;
        cached = step == 0 ? null : transform(step);
        cachedAt = worldAt = Long.MIN_VALUE;
        settled = false;
    }

    void advance(long now, double rpm) {
        double from = moving ? position(now) : end;
        // Wrap both ends together at the last chamber, including interrupted rapid shots.
        start = from;
        if (end >= capacity) {
            start -= capacity;
            end -= capacity;
        }
        end++;
        duration = 60e9 / Math.max(1, rpm);
        began = now;
        moving = true;
        cachedAt = worldAt = Long.MIN_VALUE;
        settled = false;
    }

    private double position(long now) {
        progress = Math.clamp((now - began) / duration, 0., 1.);
        double t = progress * progress * (3 - 2 * progress);
        return start + (end - start) * t;
    }

    private double[] transform(double steps) {
        return GripIK.rigid(axis, steps * (2 * Math.PI / capacity), center);
    }

    boolean carries(String bone) {
        return drum.name().equals(bone) || extractor != null && extractor.name().equals(bone);
    }

    double[] local(String bone, long now, MovingWeaponPartsData.Track shot, double u) {
        if (!settled && worldAt != now) {
            double[] index = pose(now);
            if (index == null) return null;
            double[] world = GripIK.mulNew(GripIK.mulNew(drum.bind(), index), drum.inverseBind());
            if (hinge != null && shot != null && u < 1) {
                double[] h = shot.sample(hinge.name(), u);
                if (h != null) world = GripIK.mulNew(GripIK.mulNew(GripIK.mulNew(hinge.bind(), h), hinge.inverseBind()), world);
            }
            drumLocal = GripIK.mulNew(GripIK.mulNew(drum.inverseBind(), world), drum.bind());
            if (extractor != null) extractorLocal = GripIK.mulNew(GripIK.mulNew(extractor.inverseBind(), world), extractor.bind());
            worldAt = now;
            settled = !moving && (shot == null || u >= 1);
        }
        return drum.name().equals(bone) ? drumLocal : extractorLocal;
    }

    double[] pose(long now) {
        if (moving && cachedAt != now) {
            cached = transform(position(now));
            cachedAt = now;
            if (progress == 1) moving = false;
        }
        return cached;
    }
}
