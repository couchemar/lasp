package demo;

import java.util.List;

public class Counter {
  private int count;
  private String label;

  public Counter(String label) {
    this.label = label;
  }

  int sum(int[] values) {
    int total = 0;
    for (int i = 0; i < values.length; i++) {
      total += values[i];
    }
    return total;
  }

  public static void main(String[] args) {
    Counter c = new Counter("demo");
    System.out.println(c.sum(new int[] {1, 2, 3}));
  }
}
