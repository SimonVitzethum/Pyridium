package simon.pyridium.client.world;

/** Was die Darstellung sich zu einem Wesen merkt, hängt an ihm selbst */
public interface Tracked {
    Object pyridium$track();
    void pyridium$track(Object track);
    /** Hat der Server seit der letzten Frage etwas an ihm geändert? */
    boolean pyridium$changed();
}
