package main

import "fmt"

func safeDiv(a, b int) (result int) {
	defer func() {
		if r := recover(); r != nil {
			result = -1
		}
	}()
	return a / b
}

func main() {
	fmt.Println(safeDiv(1, 0))
}
