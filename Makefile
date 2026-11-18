.PHONY: build test app run clean

build:
	swift build

test:
	Scripts/test.sh

app:
	Scripts/build-app.sh release

run: app
	open build/Arbor.app

clean:
	rm -rf .build build
