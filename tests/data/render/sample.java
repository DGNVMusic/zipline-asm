package example;

/** A counter. */
public final class Counter {
    private int value = 0;

    // add one
    public synchronized int next() {
        String label = "value: " + value;
        char c = '\n';
        return ++value;
    }
}
