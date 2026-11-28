.PHONY: build test app run dmg release clean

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

release:
	Scripts/release.sh

clean:
	rm -rf .build build
