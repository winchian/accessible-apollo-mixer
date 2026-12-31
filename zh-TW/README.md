# Apollo 無障礙混音器

在 Mac 上用 VoiceOver 操作 Universal Audio Apollo。通道、效果器、48V 和 Console 的設定，都有名稱、有數值，用鍵盤就能調。

English version: [en](../en/README.md)

## 能做什麼

1. 每個通道一條，讀到通道名稱就會報 48V 開著還是關著，例如「Analog 1, 48V on」。
2. 調推桿、左右位置、前級增益、送出、靜音、獨奏。
3. 選 UAD 效果器、調每一個旋鈕。只列出有授權的。
4. 整個混音器的設定可以存起來，之後叫回來。
5. Console 的設定：監聽、耳機、Cue、輸出、取樣率、時脈等等。

## 需要什麼

1. Mac，以及 Universal Audio Apollo 和它的 UAD 軟體。在 UAD 12.1.1、Apollo x8p Gen 2、Apple 晶片上測過，其他型號還沒測。
2. Apple 的 Command Line Tools。沒有的話，在終端機執行 `xcode-select --install`。

## 安裝

1. 下載並解壓縮。
2. 在終端機輸入 `bash` 和一個空格，把 `zh-TW` 裡的 `install.command` 貼上去，按 Return。
3. 程式會裝在家目錄的「應用程式」，名稱是「Apollo 混音器」。不需要管理者密碼。

## 使用

1. 視窗上面有三頁：Tracks 是類比輸入和 AUX，All 是全部通道，Console 是其他設定。
2. 推桿一格 1 dB，Shift 加方向鍵是 0.1 dB。
3. 每個效果按 open 會打開旋鈕清單，按 list 可以換效果。清單裡的 Channel EQ 是 UAD Cambridge，剛放上去全部是平的，需要有它的授權。
4. 每個通道的 setup 是其他設定：輸入種類、立體聲、輸出、Cue 送出。
5. 接成立體聲的一對，名稱是 Analog 7/8。

## 48V

1. 開關在每個通道名稱的正下方。
2. 打開之前一定會先問，預設是「取消」。鋁帶麥克風，或是接著其他設備的輸出，開了可能會弄壞。
3. 接成一對的，左右其實各有一顆。任何一顆開著就會報 on，開和關都是兩顆一起。
4. 在別的地方被改了，會馬上告訴你。讀不到的時候會說讀不到，不會當成關著。

## 混音設定

1. 按視窗上面的「混音設定」，可以存成新的、叫回來、用現在的蓋過去，或刪掉。
2. 叫回來之前，會先把現在的設定自動存成「叫回之前的設定」，換錯了可以換回去。
3. 存檔裡有開 48V 的話，會說出是哪幾個通道，另外問你一次。不同意的話，其他設定照樣會換。
4. 不會存監聽和耳機的音量、取樣率、時脈，避免叫回來時螢幕閱讀器突然沒聲音或變很大聲。
5. 這跟原廠 Console 的 Session 是兩種檔案，不能互開。

## 已知限制

1. 這是第一版，只有 Mac。Windows 版會在之後加進來。
2. 用的是 UA Mixer Engine 在本機的介面，不是原廠公開的，UAD 改版後可能要跟著改。
3. 這個介面沒有密碼，是 UAD 軟體自己開的。同一個網路裡的其他電腦也連得到，請只在自己信任的網路使用。
4. 把監聽靜音，或改取樣率、時脈，螢幕閱讀器可能會跟著沒聲音，所以會先問你。

## 自己改

- `mixer.swift`：混音器。
- `UAD.pm`、`mix`：混音設定的存檔和叫回，也可以在終端機單獨用。
- `tests/fake_engine.pl`：假的引擎，測試時不會動到真的 Apollo。
- 只能送 `get`、`set`、`subscribe`、`unsubscribe`。送別的指令會讓 UA Mixer Engine 當掉，重開後插件會不見。

## 作者

文謙 (Paul)，[LinkedIn](https://www.linkedin.com/in/paul-lo-145538410)。程式有問題請開 Issue。

這不是 Universal Audio 的產品，跟該公司沒有關係。Apollo、UAD 和 Universal Audio 是他們的商標。
