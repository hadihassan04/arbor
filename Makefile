.PHONY: build test app run dmg clean

build:
	swift build

test:
	Scripts/test.sh

app:
	Scripts/build-app.sh release

run: app
	open build/Arbor.app

dmg:
	Scripts/make-dmg.sh

clean:
	rm -rf .build build
