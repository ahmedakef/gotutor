package main

import "fmt"

func main() {
	week := []string{"Mon", "Tue", "Wed", "Thu", "Fri"}
	start := week[:2]
	middle := week[1:4]
	middle[0] = "Holiday"
	start = append(start, "Party")
	start = append(start, "a", "b", "c")
	start[0] = "Sunday"
	fmt.Println(week, start, middle)
}
