PLUGIN ?= flow-testing
MODE   ?= sonnet

.PHONY: up down logs ps render build health clean

up:                ## Render config + start the plugin (foreground)
	./run.sh $(PLUGIN) $(MODE)

up-detached:       ## Render config + start the plugin (background)
	RENDER_ONLY=1 ./run.sh $(PLUGIN) $(MODE)
	PLUGIN=$(PLUGIN) docker compose -p nb-$(PLUGIN) up -d

down:              ## Stop + remove the plugin's containers (graceful: SIGINT)
	PLUGIN=$(PLUGIN) docker compose -p nb-$(PLUGIN) down

logs:              ## Tail the plugin's logs
	PLUGIN=$(PLUGIN) docker compose -p nb-$(PLUGIN) logs -f

ps:                ## Show the plugin's container
	PLUGIN=$(PLUGIN) docker compose -p nb-$(PLUGIN) ps

build:             ## Build the shared nanobot image
	PLUGIN=$(PLUGIN) docker compose build

health:            ## Curl the plugin's health endpoint from the host
	curl -fsS http://127.0.0.1:18790/health && echo

clean:             ## Remove a plugin's rendered runtime (DESTROYS its session/cron state)
	rm -rf .runtime/$(PLUGIN)
