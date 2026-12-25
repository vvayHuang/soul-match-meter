# 靈魂配對測量儀 隱私權政策

最後更新：2026-12-25

「靈魂配對測量儀」（以下稱「本 App」）是一個娛樂用的小遊戲。本 App 不需要註冊，不會要求你的姓名或任何聯絡方式。為了讓配對結果自動送達對方，本 App 會在背景建立一個匿名帳號，並上傳測量序號；「報告合照」（預設開啟，可以關閉）另外會上傳一格由相機畫面算出來的熱度資料，認識你的人可能從中認得出你。說明如下。

## 不用註冊，不追蹤

- 本 App **不需要註冊**，不會要求你的姓名、電話、信箱或任何聯絡方式。配對用的是下面說明的匿名帳號。
- 本 App **不使用**任何廣告、分析或追蹤工具。
- 本 App 唯一會連上網路的地方，是下面說明的「配對伺服器」，「報告合照」的熱度資料也經由它傳送。

## 配對伺服器

App 與網頁版都透過「配對伺服器」配對，做法如下：

- **匿名帳號**：不需要註冊。第一次配對時，本 App 會在背景建立一個匿名帳號，只是一串隨機 ID，不含姓名、信箱、電話、裝置識別碼或任何個人資料。它存在你的手機上，用來分辨哪一輪是你開的、哪一輪是你加入的；刪除 App 就會換一個新的。
- **怎麼配對**：先測的一方測量完成時，本 App 會用他的序號開一輪配對；後測的一方輸入這組序號加入，測量完成時把自己的序號送回這一輪，先測的一方不用手動輸入就能收到結果。等待期間，先測一方的 App 會向配對伺服器查詢這一輪的狀態。
- **配對紀錄**：每一輪配對在伺服器上記錄一筆：雙方的測量序號、雙方的匿名 ID、這一輪的狀態（等待中、作答中、完成、已結束、已過期）與時間，以及開啟「報告合照」時雙方的熱度資料（見下面「報告合照」）。序號只代表你選的三個答案，不含任何個人資料。
- **誰看得到**：只有這一輪的雙方讀得到這筆紀錄。熱度資料只在雙方都開啟「報告合照」、而且這一輪完成後，才交給對方。
- **防止亂試序號**：伺服器會記下每個匿名帳號一小時內輸入錯誤的次數，太多次就暫停一段時間。這個次數不會和你的序號或答案放在一起，兩小時內刪除。
- **結束與使用一次**：先測的一方可以隨時結束這一輪；一組序號只能完成一次。結束、完成或過期的序號不能再用來配對。
- **保存期間**：每一筆紀錄在建立 **48 小時**後刪除。一輪在建立後 24 小時內沒有完成，就會過期。
- **主機**：配對伺服器由 Supabase 代管。和所有網路服務一樣，連線時 Supabase 會處理 IP 位址等連線資訊；我們不會用它來辨識你。

## 相機

- 本 App 會使用前鏡頭，把畫面即時模擬成「熱像」效果。
- 鏡頭畫面**只在你的手機上即時處理**，不會錄影，鏡頭畫面本身也不會上傳。
- 測量完成的那一刻，本 App 會留下當下那一格熱像畫面，當作收據與報告的背景。這一格畫面本身只暫存在 App 執行期間，關掉 App 就消失；只有在你按下「匯出熱像報告」時，才會成為報告圖片的一部分，由你決定存到哪裡、傳給誰。開啟「報告合照」時，它會另外縮成一格熱度資料，見下面「報告合照」。
- 你可以拒絕相機權限，App 會改用靜態圖片，功能照常可以使用。

## 報告合照

「報告合照」讓雙方的報告都出現對方的熱像，App 與網頁版相同。它**預設開啟**，可以在「設定」關閉；關閉之後的測量不會上傳或保存熱度資料。開啟時的做法如下：

- 測量完成那一格熱像會縮成一格**熱度數值**（96×128 格，每格只有冷熱程度）。它不是照片，沒有顏色，但畫出來和你在畫面上看到的熱像差不多清楚，看得出臉的輪廓與五官，認識你的人可能認得出來。
- 這格熱度資料會送到配對伺服器：先測的一方在測量完成、開這一輪時送出；後測的一方在測量完成、送回序號時一起送出。
- 熱度資料跟著那一輪的紀錄，在建立 **48 小時**後刪除。
- 只有在雙方都開啟「報告合照」、而且這一輪完成後，熱度資料才會交給這一輪的另一方。只有序號查不到熱度資料，但拿到序號的人可以搶先加入這一輪；他開著「報告合照」測完，就會收到先測一方的熱度資料。請只把序號傳給你想配對的人。
- 你和對方的熱度資料會跟著那筆紀錄存在你的裝置上，讓你之後重開報告時還看得到合照；清空紀錄就會刪除。
- 你關閉了「報告合照」或拒絕相機權限時，不會上傳也不會保存你的熱度資料；對方關閉時，你的熱度資料不會交給對方。這些情況下報告改用靜態圖片。

## 相簿

- 只有在你按下「匯出熱像報告」並選擇「儲存影像」時，本 App 才會把報告圖片**加入**你的相簿。
- 本 App **不會讀取**你相簿裡的任何照片。

## 存在手機上的資料

- 你的歷史紀錄只存在你的手機上，用來讓你關掉 App 後可以繼續配對。紀錄裡包含測量序號，以及開啟「報告合照」時你和對方的熱度資料；它們只會依上面「配對伺服器」與「報告合照」的說明上傳。
- 匿名帳號的登入資料也存在你的手機上（見上面「配對伺服器」）。
- 歷史紀錄可以在「紀錄」頁按「清空紀錄」刪除；還在等待的那一輪會一起結束。刪除 App 會移除所有資料，包括匿名帳號的登入資料。

## 複製與分享

- 序號只會在**你主動按下複製**時放進剪貼簿，由你自己貼給對方。
- 報告圖片只會在**你主動按下匯出**時，透過系統分享選單傳給你選擇的對象。
- 除了上面「配對伺服器」說明的測量序號與「報告合照」說明的熱度資料，本 App 不會自動傳送任何內容。

## 網頁版

本 App 另有網頁版，以上原則同樣適用，另外說明如下：

- 網頁版**不需要註冊**，也**不使用**任何廣告、分析或追蹤工具。除了載入網頁本身與上面說明的「配對伺服器」，不會再連上網路。
- 網頁版的匿名帳號存在**這個瀏覽器**裡；清除瀏覽器的網站資料就會換一個新的。
- 你的紀錄只存在**你這台裝置的瀏覽器**裡，我們看不到。測量序號與熱度資料只會依上面「配對伺服器」與「報告合照」的說明上傳。清除瀏覽器的網站資料就會全部刪除；使用私密瀏覽時不會保留。
- 網頁版會在你第一次點擊畫面後，請瀏覽器詢問是否允許使用前鏡頭，用來把畫面即時模擬成「熱像」效果。鏡頭畫面**只在你的瀏覽器裡即時處理**，不會錄影，鏡頭畫面本身也不會上傳。你可以拒絕，網頁會改用靜態圖片，功能照常可以使用。
- 測量完成的那一刻，網頁會留下當下那一格熱像畫面，當作收據與報告的背景。這一格畫面本身只暫存在這個分頁裡，關掉或重新整理就消失；只有在你按下「匯出熱像報告」時，才會成為報告圖片的一部分，由你決定存到哪裡、傳給誰。「報告合照」的做法同上。
- 網頁版不會讀取你的相簿。
- 放進剪貼簿的內容只有你的序號。序號只代表你選的三個答案，不含任何個人資料。
- 和所有網站一樣，開啟網頁時，網站主機可能會記錄 IP 位址等連線資訊；我們不會取得或使用這些資訊。

## 兒童

本 App 不針對兒童設計。

## 聯絡我們

如對本政策有任何疑問，請來信：[soulmatchmeter@gmail.com](mailto:soulmatchmeter@gmail.com)

---

# Soul Match Meter Privacy Policy

Last updated: 2026-12-25

Soul Match Meter ("the App") is an entertainment app. It needs no sign-up and never asks for your name or contact details. To deliver a match result to the other person automatically, the App quietly creates an anonymous account and uploads measurement serials; "Pair photo" (on by default; you can turn it off) also uploads a heat grid computed from the camera view, from which someone who knows you may recognise you. Details are below.

- **No sign-up, no tracking.** The App needs no sign-up and never asks for your name, phone number, email, or any contact details; pairing uses the anonymous account described below. It uses no advertising, analytics, or tracking tools. The only time it uses the network is the pairing server below, which also carries Pair photo's heat grids.
- **Pairing server.** The App and the web version both pair through a pairing server. Nobody signs up: the first time you pair, the App quietly creates an anonymous account, which is only a random ID with no name, email, phone number, device identifier, or other personal data. It is kept on your phone to tell which rounds you started and which you joined; deleting the App replaces it with a new one. When the person who measures first finishes measuring, the App opens a round with their serial; the other person joins it by entering that serial and, when they finish measuring, sends their own serial back to the round, so the first person receives the result without typing anything in. While waiting, the first person's App asks the server how the round is going. For each round the server keeps one record: both people's serials, both anonymous IDs, the round's state (waiting, answering, done, ended, or expired) and times, and both people's heat grids when "Pair photo" is on (see below). A serial encodes only your three answers and contains no personal data. Only the two people in a round can read its record, and a heat grid is given to the other person only when both have Pair photo on and the round is done. To stop people from trying serials at random, the server counts how many wrong serials each anonymous account enters within an hour, and pauses an account that enters too many; the count is kept apart from your serials and answers and is deleted within two hours. The person who measures first can end a round at any time, and a serial can complete only one round; an ended, finished, or expired serial can't be used to pair again. Each record is deleted **48 hours** after it is created, and a round that isn't finished within 24 hours expires. The pairing server is hosted by Supabase; as with any network service, Supabase processes connection details such as IP addresses. We do not use them to identify you.
- **Camera.** The front camera is used to render a simulated thermal view. Camera frames are processed on your device in real time and are never recorded, and the frames themselves are never uploaded. The single frame frozen when a measurement completes is itself kept only while the App is running, as the backdrop of the receipt and the report, and becomes part of a report image only if you export one; with "Pair photo" on it is also reduced to a heat grid, as described next. You can deny camera access and the App still works.
- **Pair photo (on by default; you can turn it off).** Pair photo lets both reports show the other person's thermal image, in the App and the web version alike. You can turn it off in Settings; measurements taken after that upload and save no heat grid. While it is on, the frozen frame is reduced to a grid of heat values (96×128 cells, each holding only how warm it is). It is not a photo and has no colour, but drawn out it is about as clear as the thermal view you see on screen: the outline of a face and its features can be made out, and someone who knows you may recognise you. The grid is sent to the pairing server: by the person who measures first when they finish measuring and open the round, and by the person who measures second together with their serial. Grids are deleted with the round's record, 48 hours after it is created. A grid is given to the other person in the round only when both have Pair photo on and the round is done. A serial alone is not enough to look a grid up, but anyone who has it can join the round before the person you meant it for and, by finishing a measurement with Pair photo on, receive the first person's grid. Give your serial only to the person you want to match with. Both grids are saved with that entry on your device so the report still shows the pair later; clearing the log removes them. If you have Pair photo off or decline the camera, your heat grid is neither uploaded nor saved; if the other person has it off, your grid is not given to them. In those cases the report uses still images.
- **Photos.** The App only adds an image to your photo library when you export a report and choose "Save Image". It never reads your photos.
- **On-device data.** Your history is stored only on your device so you can resume a pairing. It holds serials and, with Pair photo on, both people's heat grids; these are uploaded only as described under the pairing server and Pair photo. The anonymous account's sign-in details are kept on your phone too. You can clear the history on the Log screen, which also ends a round that is still waiting; deleting the App removes all of it, including the anonymous account's sign-in details.
- **Copying and sharing.** Your serial goes to the clipboard only when you choose to copy it, for you to paste to the other person. Report images are sent only when you choose to export them through the system share sheet. Apart from the serials and heat grids described above, the App never sends anything on its own.
- **Web version.** The web version needs no sign-up and has no advertising, analytics, or tracking, and uses the network only to load the page itself and for the pairing server described above. Its anonymous account is kept in that browser; clearing the site's data replaces it with a new one. Your history stays in your browser's storage on your device; clearing the site's data removes it. After your first tap it asks the browser for the front camera, to render a simulated thermal view. Camera frames are processed in your browser in real time and are never recorded, and the frames themselves are never uploaded; you can decline and it uses still images instead. The single frame frozen when a measurement completes is kept only in the open tab, as the backdrop of the receipt and the report, and becomes part of a report image only if you export one. Pair photo works as described above. It never reads your photos. Copying puts only your serial on the clipboard; it encodes only your three answers. As with any website, the host may log connection details such as IP addresses when the page is opened; we do not obtain or use them.

Contact: [soulmatchmeter@gmail.com](mailto:soulmatchmeter@gmail.com)
