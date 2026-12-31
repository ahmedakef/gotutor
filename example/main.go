package main

import (
	"fmt"
	"sync"
	"time"
)

// Kitchen counts the dishes that are ready.
type Kitchen struct {
	mu    sync.Mutex
	wg    sync.WaitGroup
	Ready int
}

// cook takes orders until there are no more.
func cook(name string, orders <-chan string, k *Kitchen) {
	defer k.wg.Done()
	for dish := range orders {
		time.Sleep(time.Second) // the other goroutines go on
		k.mu.Lock()
		k.Ready++ // k points to kitchen in main
		k.mu.Unlock()
		fmt.Println(name, "made", dish)
	}
}

func main() {
	menu := []string{"soup", "rice", "eggs", "fish", "cake"}
	lunch := menu[:4] // the same array as menu, not a copy

	var kitchen Kitchen
	orders := make(chan string, 1)

	kitchen.wg.Add(2)
	go cook("Ann", orders, &kitchen)
	go cook("Bob", orders, &kitchen)

	for _, dish := range lunch {
		orders <- dish // waits while the channel is full
	}
	close(orders)
	kitchen.wg.Wait() // waits until both cooks are done
	fmt.Println(kitchen.Ready, "dishes are ready")
}
