APP    = XL2430.app
BIN    = xl2430-menubar
CC     = swiftc
FLAGS  = -O

all: $(APP)

$(APP): $(BIN).swift
	mkdir -p $(APP)/Contents/MacOS
	$(CC) $(FLAGS) -o $(APP)/Contents/MacOS/$(BIN) $(BIN).swift
	printf '%s\n' \
	  '<?xml version="1.0" encoding="UTF-8"?>' \
	  '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
	  '<plist version="1.0"><dict>' \
	  '  <key>CFBundleName</key><string>XL2430</string>' \
	  '  <key>CFBundleDisplayName</key><string>XL2430</string>' \
	  '  <key>CFBundleIdentifier</key><string>com.ganzella.xl2430</string>' \
	  '  <key>CFBundleExecutable</key><string>$(BIN)</string>' \
	  '  <key>CFBundlePackageType</key><string>APPL</string>' \
	  '  <key>CFBundleShortVersionString</key><string>1.0</string>' \
	  '  <key>LSMinimumSystemVersion</key><string>11.0</string>' \
	  '  <key>LSUIElement</key><true/>' \
	  '</dict></plist>' > $(APP)/Contents/Info.plist
	@echo "pronto: $(APP)"

run: $(APP)
	open $(APP)

install: $(APP)
	rm -rf /Applications/$(APP)
	cp -R $(APP) /Applications/
	@echo "instalado em /Applications/$(APP)"

clean:
	rm -rf $(APP)

.PHONY: all run install clean
