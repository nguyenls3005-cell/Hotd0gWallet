# Hotd0g Wallet

Đổi ảnh nền Apple Wallet và 4 số cuối (••••xxxx) dùng hotd0g sandbox escape.

## Cài đặt

1. Copy `Hotd0gShim.h` và `Hotd0gShim.m` từ project hotd0g gốc vào `Hotd0gWallet/Bridge/`
2. `brew install xcodegen && xcodegen generate`
3. Build qua Xcode hoặc GitHub Actions

## Build local

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project Hotd0gWallet.xcodeproj \
  -scheme Hotd0gWallet -configuration Release \
  -sdk iphoneos -arch arm64 \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  build
