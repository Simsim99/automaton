.PHONY: up down clean logs check chaos

up:
	docker compose up -d --build
	@docker compose ps

down:
	docker compose down

clean:
	docker compose down -v

logs:
	docker compose logs -f

check:
	curl -sf localhost:8080/ -o /dev/null
	curl -sf localhost:8080/notes -o /dev/null
	curl -sf -X POST localhost:8080/notes -H 'Content-Type: application/json' -d '{"title":"smoke"}' -o /dev/null
	curl -sf localhost:8080/notes | grep -q smoke
	@echo OK

chaos:
	./scripts/chaos.sh