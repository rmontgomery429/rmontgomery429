.PHONY: cleanup setup-crontab uninstall-crontab

cleanup: setup-crontab
	./cleanup.rb

setup-crontab:
	@crontab -l 2>/dev/null | grep -q "$(CURDIR)/cleanup.rb" || \
		((crontab -l 2>/dev/null | grep -v "cleanup"; echo "0 * * * * $(CURDIR)/cleanup.rb") | crontab - && echo "Cron job installed.")

uninstall-crontab:
	@(crontab -l 2>/dev/null | grep -v "cleanup") | crontab -
	@echo "Cron job removed."
