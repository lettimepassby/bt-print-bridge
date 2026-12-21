BIN := bt-print-bridge

$(BIN): main.swift Info.plist
	swiftc -O main.swift -o $(BIN) \
		-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
	codesign -f -s - -i local.btprintbridge $(BIN)

clean:
	rm -rf $(BIN) _CodeSignature

.PHONY: clean
