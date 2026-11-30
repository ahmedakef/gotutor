package main

import "fmt"

func send(ch chan<- string, msg string) {
	ch <- msg
}

func main() {
	ping := make(chan string)
	pong := make(chan string)
	go send(ping, "ping")
	go send(pong, "pong")
	for i := 0; i < 2; i++ {
		select {
		case msg := <-ping:
			fmt.Println(msg)
		case msg := <-pong:
			fmt.Println(msg)
		}
	}
}
