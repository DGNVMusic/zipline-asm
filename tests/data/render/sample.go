package main

import "fmt"

// Point is a place.
type Point struct{ X, Y int }

func (p Point) String() string { return fmt.Sprintf("(%d,%d)", p.X, p.Y) }

func main() {
	raw := `a raw
string`
	/* block */
	for i := 0; i < 3; i++ {
		fmt.Println(Point{i, i * 2}, raw, 'r')
	}
}
