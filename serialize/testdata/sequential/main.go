package main

import "fmt"

func square(n int) int {
	return n * n
}

func main() {
	sum := 0
	for i := 0; i < 3; i++ {
		sum += square(i)
	}
	fmt.Println(sum)
}
