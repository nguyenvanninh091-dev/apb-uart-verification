# Kế hoạch kiểm chứng APB-UART

Căn cứ mục 1–7 và 8.3 của [đặc tả ET4356](../Uart-archive-433/SPEC-APB-UART.pdf). Mỗi test bắt đầu bằng reset cứng. Ký hiệu A là sườn lên chốt pha truy cập APB, có psel và penable cùng bật. Monitor đọc dữ liệu và lỗi tại A, trước cập nhật thanh ghi. A+1 là sườn lên kế tiếp. Mọi phép so sánh đều coi X hoặc Z ở trường cần kiểm là sai.

## Thứ tự chạy và điều kiện chốt

Trong WSL, tại `/mnt/d/Uart`, chạy `make full` để thực hiện **433 lượt** gồm 21 lượt chính, 20 lượt biên, 128 chuỗi có trạng thái và 264 lượt quét sâu (254 lượt bổ sung và 10 lượt APB). Lệnh khởi động và bước đối chiếu không tính vào tổng này.

Các liên kết đến kết quả, log và độ phủ trong kế hoạch này mở bằng chứng của [bản lưu 433 lượt](../Uart-archive-433/bug-report.md). Khi chạy lại, xem `logs/` và `coverage/` trong thư mục hiện tại. Các liên kết tới mã nguồn trỏ đến bộ test đang dùng.

| Tầng | Câu hỏi kiểm chứng | Lệnh và bằng chứng |
|---|---|---|
| Khởi động | Môi trường có chạy đúng và reset có đúng mặc định? | `bash run.sh +TEST=reset +SEED=1` |
| Hồi quy chính | Các chức năng bắt buộc ở mục 8.3 đã được kích thích và tự kiểm chưa? | `bash scripts/regression.sh` · [21 lượt](../Uart-archive-433/logs/summary.md) · [UCDB chính](../Uart-archive-433/coverage/summary.md) |
| Biên và tương tác | Hai sự kiện xảy ra gần nhau có làm sai dữ liệu, thời điểm hoặc cờ? | `bash scripts/edges.sh all` · [G01–G20](../Uart-archive-433/logs/edges/summary.md) |
| Chuỗi có trạng thái | Tác dụng phụ của các lệnh trước có được giữ đúng qua nhiều bước? | `bash scripts/state.sh all` · [128 seed](../Uart-archive-433/logs/state/summary.md) |
| Quét độc lập | Có thiếu tổ hợp dữ liệu, tốc độ, địa chỉ, strobe, pha hoặc trạng thái? | `bash scripts/deep.sh all` · [9 nhóm](../Uart-archive-433/logs/deep/summary.md) · [APB](../Uart-archive-433/logs/deep/apb.md) |
| Chốt | Có lượt thiếu, trùng, sai mã test, sai số thứ tự, timeout, vi phạm assertion hoặc sai khác chưa phân loại? | `make audit` · [Bảng tra lỗi](../Uart-archive-433/logs/debug.md) · [Báo cáo](../Uart-archive-433/bug-report.md) |

Chạy lại từng nhóm có sai khác ngoài dự kiến. Dùng cùng seed, đối chiếu đặc tả, lệnh APB, mốc thời gian và VCD trước khi quy lỗi. Một nhóm có thể đạt đủ điểm phủ và vẫn FAIL. Giữ riêng ba loại số liệu gồm điểm SVA, tổ hợp kích thích và phép so sánh của scoreboard.

## Chuỗi giao dịch có trạng thái

[StateTest](tb/tests/state_test.sv) chạy 128 seed, mỗi seed 512 bước. Giữ 16 seed ban đầu và thêm 112 seed từ 10001 đến 10112. Mỗi bước chọn một trong 14 thao tác. Sau reset đầu lượt, mô hình giữ nguyên lịch sử qua các bước cho tới khi phát sinh lệnh reset hoặc reset cứng. Những lần đọc kiểm tra xen giữa các thao tác được tính vào số giao dịch APB.

- [UartStateModel](tb/env/reference_model.sv) dự đoán phản hồi bằng trạng thái trước ACCESS. Ghi hợp lệ mới cập nhật byte lane. Đọc RXDATA trả byte cũ trước khi xóa cờ. TX chốt byte tại lần start được chấp nhận, kể cả khi đang bị CTS chặn. Reset mềm giữ CTS bên ngoài. Mô hình không nhận dữ liệu từ monitor.
- [StateGenerator](tb/tests/state_test.sv) dùng `$urandom_range` và kiểm tra ràng buộc theo mục 9.4. Tăng xác suất nhả CTS khi có byte chờ và đọc khi RX đầy. Sinh cả lệnh hợp lệ và lệnh dự kiến bị từ chối. Các lần ghi BAUD được chấp nhận đều nằm trong bảng bảy tốc độ bắt buộc. Lỗi parity chỉ được cấy khi bật parity. Vị trí stop phải thuộc dạng khung. Độ lệch tốc độ từ −2% đến +2%.
- Đọc STAT sau hai độ dài bit để lấy mẫu giữa khung, thực hiện thêm một truy cập ngẫu nhiên nếu đang bận, rồi đọc lại STAT. Nếu chỉ phát TX, đọc STAT trong stop cuối, đo từ cạnh start TX trên dây. Sau khi khung ổn định, kiểm TX, RTS, IRQ và STAT. Cứ 16 bước đọc thêm CFG, BAUD, IER, TXDATA, CTRL. Chỉ đọc RXDATA khi kịch bản yêu cầu để giữ trường hợp tràn.
- Đối chiếu VCD độc lập theo mục 3.4, 5.5 và 7 tại các điểm H10, H12, H21, H22 và mọi lần đọc STAT hợp lệ. Ở A−1 ps, RTS_N phải bằng phép OR của STAT[5] và STAT[1]. Nếu sau ghi IER có chọn lane 0, lệnh kế là đọc STAT tại A+3…A+6 và không có reset xen giữa, đối chiếu IRQ với mặt nạ vừa ghi và cờ quan sát. Ghi riêng các chênh lệch để xét khả năng cờ vừa đổi trong khoảng trễ cho phép. Rà các cạnh IRQ và RTS_N ngoài reset, đánh dấu cạnh trái pha để xem lại. Không suy ra vi phạm thời hạn chỉ từ pha cạnh.
- Mô hình cập nhật theo giao dịch và sự kiện khung. Các kiểm tra tại ranh giới từng chu kỳ, chuyển nguồn IRQ đồng thời và reset giữa pha APB vẫn dùng các test chuyên biệt ở dưới. Không suy ra thời điểm lấy mẫu nội bộ từ giá trị thanh ghi DUT.

| Điểm SVA | Phạm vi theo đặc tả | Kích thích và tiêu chí |
|---|---|---|
| H00–H04 | 3.3, 5.1–2, 5.4 | Đọc TXDATA khác 0, ghi một phần, start bị CTS chặn, nhả byte đang chờ, start khi TX tắt. Chỉ phát byte đã chốt nếu lệnh hợp lệ |
| H05–H09 | 3.1–4, 5.5 | Song công, RX tắt, sai parity, sai stop, overrun. Giữ byte và cờ của ký tự đầu khi tràn |
| H10–H12 | 5.2, 5.5–6, 7 | Đọc xóa lỗi, đổi CFG hoặc IER khi chưa đọc byte. Đối chiếu trạng thái và chân sau thời gian cho phép |
| H13–H18 | 6.1–2 | E1, E2, E3, E4 khi TX bận, E4 khi RX bận, E5. Lệnh lỗi giữ nguyên trạng thái, kể cả khi lệnh tiếp theo phụ thuộc lệnh trước |
| H19–H23 | 1, 3.2–5, 7 | Reset mềm khi chờ CTS, reset cứng khi RX đầy, đọc RXDATA khi nhận, đổi IER giữa khung, hủy khung bằng reset. Kiểm trạng thái còn lại và khả năng tiếp tục |

Trong bộ `state`, xung nhiễu đơn dài 0,25 bit, sau đó RX giữ mức cao ít nhất một bit. Các phép [đối chứng seed 4356](../Uart-archive-433/logs/state/diagnostic/summary.md) và [14 phần khảo sát hai xung](../Uart-archive-433/logs/deep/pulse.md) nằm riêng trong bản lưu, ngoài 433 lượt.

Đối chiếu [log, VCD và số bước chạm mỗi điểm](../Uart-archive-433/logs/state/summary.md) với [24 cover property](../Uart-archive-433/coverage/state.txt). Một bước có thể chạm nhiều điểm. [state_audit.py](tools/state_audit.py) kiểm thời điểm bus, chữ ký sai khác và số lượt. Chạy lại bằng cùng seed và số bước đến vị trí cần khảo sát, đối chiếu từng dòng với phần đầu của lượt gốc.

## Truy vết lỗi từ scoreboard

Mỗi lượt có một dòng `BEGIN` và một dòng `RESULT` cùng mã test, seed và số phần nếu có. Mỗi `MISMATCH` phải khớp mã lượt, có `seq` tăng nghiêm ngặt trong phạm vi số phép kiểm, tên rule, thời điểm, tình huống và cặp giá trị kỳ vọng, quan sát. [Bộ kiểm tra log](tools/audit_common.py) đối chiếu từng lượt trước khi phân loại. Với chuỗi có trạng thái, đối chiếu thêm `prdata` của mọi lệnh đọc với VCD.

| Mã | Phép kiểm liên quan | Đối chứng để tách lỗi |
|---|---|---|
| U01 | `TXDATA_READ` | `repro`, `readback`, `isolate`. Giữ TX cố định, đổi RX và kiểm hiệu lực ghi qua đường phát |
| U02 | `TX_DATA` | `repro`, `bytes`, `payload`. Đo N bit thấp ở tâm bit, dùng 0x00 để loại giả thuyết đổi thứ tự bit |
| U03 | `STOP_STAT`, `STOP_IRQ`, `TX_DONE`, `TX_BAUD`, `TX_RESTART`, `STAT_READ` trong lần thăm dò stop cuối | `frames`, `restart`, `state`. So một và hai stop, xác nhận bằng STAT và hai cạnh start thật |

Tên rule mô tả phép đo. [Bảng tra](../Uart-archive-433/logs/debug.md) dùng kết quả phân loại của từng bộ test. Sai khác chưa khớp bằng chứng phải được điều tra riêng. Các trường log phục vụ truy vết, không tăng số điểm phủ.

`repro` và `frames` dùng chung [probe_last_stop()](tb/tests/uart_test.sv#L100). Tính thời điểm đọc từ cạnh start, số bit cấu hình và BAUD. `repro` ghi thêm mức IRQ, `frames` đọc lại STAT sau thời điểm dự kiến hoàn tất. Giữ nguyên các điểm phủ của ma trận TX 24 dạng × 7 tốc độ.

## Biên và tương tác G01–G20

Mỗi nhóm có một cover property khi đã chạy hết vòng lặp. [EdgeTest](tb/tests/edge_test.sv) và [CrossTest](tb/tests/cross_test.sv) chạy 8.923 tổ hợp. [Công cụ đối chiếu](tools/edge_audit.py) so tập tọa độ, thứ tự và số lượng với log, kiểm tra độc lập các tín hiệu trong từng VCD. Mỗi dòng `POINT` trong log mang tọa độ riêng để đối chiếu với tập dự kiến. Mốc A là sườn chốt lệnh đang xét. Dùng 115200 baud, 8N1 nếu dòng không nêu khác. Giữ kỳ vọng của đặc tả kể cả với ba lỗi đã biết.

| Nhóm · mục | Kích thích và điểm phủ | Tiêu chí tại cổng |
|---|---|---|
| G01 · 3.1, 5.2 | 8 dạng không parity × 7 baud × 2 mức parity_type | TX và RX dùng cùng số bit, nội dung và stop cho cả hai mức. Kiểm cả thời điểm IRQ cuối TX |
| G02 · 3.5, 6 | Sau reset mềm, 8 địa chỉ × (đọc hoặc 16 strobe ghi). SETUP tại A+2, ACCESS tại A+3 | Kiểm đúng mốc 120 ns, dữ liệu, lỗi và trạng thái sau lệnh. Giữ đối chứng A+4 ở APB phần 7. Tách trường hợp đặc tả hiểu chu kỳ thứ ba là SETUP |
| G03 · 1, 2 | Kéo presetn thấp giữa SETUP hoặc ACCESS của 4 lệnh | Sau khi reset có hiệu lực, kiểm 5 chân ra và 7 giá trị mặc định sau nhả. Không chấm dữ liệu trả về của giao dịch dở |
| G04 · 3.2, 5.5 | 12 dạng hai stop × 7 baud, kéo thấp cả hai stop | frame_err=1, đúng byte, IRQ lỗi bật, đọc RXDATA xóa cờ |
| G05 · 3.2, 5.5 | 8E1, 4 tổ hợp lỗi khung đầu × 4 lỗi khung sau × độ dài 3–5 | Sau mỗi lần tràn phải giữ byte và lỗi đầu, overrun=1. Sau đọc phải nhận được byte mới |
| G06 · 3.3, 7 | Chuyển nguồn IRQ TX sang RX và ngược lại ở −1, 0, +1 clock | Đối chiếu cạnh TX, RTS và sườn chốt lệnh. Kiểm IRQ khi nguồn ổn định và ghi riêng độ rộng xung thấp trong cửa sổ trễ |
| G07 · 5.3 | 42 cặp tốc độ bắt buộc khác nhau có thứ tự | Ghi BAUD mới giữa hai khung, kiểm khung song công đầu tiên sau đổi và khung đối chứng |
| G08 · 5.3 | div_int = 1, 2, 3, 4094, 4095 × 16 phần lẻ, thêm hai lần đổi cực trị | Đo khoảng giữa các cạnh dữ liệu TX xen kẽ, sai số từng bit tối đa 1 clock. Đây là phép thử mở rộng, tách khỏi kết luận tốc độ bắt buộc |
| G09 · 3.3 | Cho phép CTS quanh sườn chốt start ở −81, −41, −1, +1, +41, +81 ns | TX chờ cho tới khi có lệnh và có phép, chỉ phát một khung. Không giả định trễ đồng bộ cố định |
| G10 · 3.2 | 7 baud × xung thấp 10%, 25%, 39% T × khoảng nghỉ 0,5, 0,75, 1 T | Không cờ giả, nhận đúng khung hợp lệ sát sau nhiễu |
| G11 · 3.1–4 | 1.000 khung RX liên tiếp không chèn nghỉ và 1.000 lần phát TX liên tiếp | Đọc từng byte RX trước khi tràn, đối chiếu thứ tự và trạng thái. TX phát lại ngay khi hoàn tất kiểm tra khung trước |
| G12 · 3.5, 5.4 | Cặp reset mềm cách 3–6 clock, có hoặc không kèm start | Reset ưu tiên, không phát ngoài ý muốn, đọc mặc định và nhận lại khung hợp lệ |
| G13 · 5, 6.2 | 16 strobe trong lúc TX và RX hoạt động, ghi bit RFU ở CFG, BAUD, CTRL, IER | E4 theo lane hữu hiệu, không được kích start/reset, không đổi cấu hình hay làm hỏng khung |
| G14 · 3.4, 7 | 8 mask IER × 4 tổ hợp lỗi 8E1 | Theo dõi IRQ và RTS từng clock qua nhận, giữ và xóa. IRQ cho phép trễ 2 clock. Đối chiếu thêm các cạnh ngoài dự kiến trên VCD |
| G15 · 3.2, 5.5, 7 | 600 ca tại 115200. Gây overrun bằng 96 và 37, đọc khi đang nhận 65 tại các mốc từ 1T đến (N+1)T. Tọa độ (dạng, vị trí, lỗi cũ) | Trước đọc, STAT có busy, done, overrun và lỗi byte đầu. RXDATA trả 96 theo độ rộng, đọc xóa cờ nhưng giữ busy. Kiểm RTS, IRQ rồi byte mới với lỗi đảo lại |
| G16 · 3.2 | 2.240 xung rời, 8E2. Tọa độ (baud, pha 0–39 ns cộng 250 ps sau sườn xuống pclk, k=0–7). Độ rộng là số ns nguyên lớn nhất dưới 0,4T của cả tốc độ danh định và tốc độ theo BAUD, trừ k ns | Sau khi RX lên cao thêm 1,1T, STAT=01, IRQ và RTS_N thấp. Sau mỗi 320 xung phải nhận được A5. Kiểm pha, độ rộng xung và cạnh RTS_N trên VCD |
| G17 · 3.2, 5.2, 5.5 | 1.920 ca tại 115200, đủ 24 × 24 cặp dạng khung. Tọa độ (dạng cũ, dạng mới, lỗi cũ). Đổi CFG khi FD chưa đọc | Sau ghi, STAT giữ lỗi cũ, RXDATA trả FD theo số bit cũ. Kiểm xóa cờ, nhận DA theo số bit mới và kiểm IRQ |
| G18 · 3.3, 5.5, 6.2, 7 | 512 ca 8E1. TX chờ CTS, RX giữ 96 và đang nhận 37. Tọa độ (16 strobe, 8 mask IER, 4 tổ hợp lỗi). Ghi TXDATA, CTRL, CFG, BAUD rồi IER | Tại ACCESS, E3/E4 theo lane, IER vẫn ghi được theo lane 0. Kiểm lại cấu hình, IRQ, overrun, byte cũ và TX luôn cao. Reset mềm kèm start sau mỗi ca |
| G19 · 3.2, 5.5 | 672 cặp khung liên tiếp. Tọa độ (24 dạng, 7 baud, 4 cặp sai lệch). Hai bit thấp của k chọn tốc độ từng khung, 1 là +2%, 0 là −2%. Khung 55 sai parity nếu có, AA sai stop cuối | Kiểm hai cạnh start không chèn nghỉ. Đọc byte đầu ở khoảng 2T trong khung sau, chỉ busy còn bật ở phía RX. Kiểm AA, frame_err, xóa cờ và IRQ |
| G20 · 3.2, 5.5, 7 | 336 ca. Một sườn xuống, giữ RX thấp 3 độ dài khung. Tọa độ (24 dạng, 7 baud, đọc sau hoặc trong xung) | Chỉ nhận một byte 00 với frame_err, thêm parity_err nếu parity lẻ. Kiểm STAT, IRQ, RTS_N ở 1,25 và 2,25 khung, không có byte tự phát hay overrun. Sau xung nhận lại 69 |

## Quy ước và mô hình

- Clock 25 MHz, chu kỳ 40 ns. APB đổi tín hiệu tại sườn xuống. Mỗi truy cập gồm một chu kỳ setup và một chu kỳ access. Kiểm tra pready liên tục tại sườn lên, pslverr chỉ hợp lệ trong access. Không so prdata khi không đọc.
- [apb_if](tb/agent/apb_agent.sv) dùng cùng `drive()` cho truy cập UART và truy cập slave khác. `capture()` tạo bản ghi mới từ `mon_cb`, chỉ chuyển giao dịch có chọn UART cho scoreboard. Phần APB 0 kiểm riêng các pha access khi PSEL UART bằng 0.
- [uart_if](tb/agent/uart_agent.sv) tạo sóng RX từ thông số khung. Test `skew` dùng cùng driver như các khung RX thông thường, với `skew_pct` kiểu `real` và không thêm khoảng nghỉ. Hai test `recovery` và `resetpos` dùng `drive_prefix()` cắt khung ở vị trí cần reset. Các đoạn khung bị cắt và xung nhiễu không tính vào số khung RX hoàn chỉnh trong `WRAP`.
- Thanh ghi ở dạng hex. TXDATA 00, RXDATA 04, CFG 08, CTRL 0C, STAT 10, BAUD 14, IER 18. STAT[7:0] từ cao xuống là overrun, frame_err, rx_dis, tx_dis, rx_busy, parity_err, rx_done, tx_done.
- Dạng f = (số bit dữ liệu − 5) + 4 × (số stop − 1) + 8 × p, p = 0/1/2 cho không parity/lẻ/chẵn. Chỉ dùng N bit thấp, LSB trước. Parity chẵn bằng XOR của N bit, lẻ bằng đảo XOR. T = 1/baud danh định. TX đo từ cạnh xuống đầu khung. RX phát độc lập với chu kỳ T/(1 + δ).
- Thứ tự b và mã BAUD theo bảng 5.3 là 2400/128B, 4800/8145, 9600/C0A2, 19200/6051, 38400/B028, 57600/201B, 115200/900D. Độ dài dự đoán B = 16 × div_int + div_frac chu kỳ. Tốc độ mở rộng nằm ngoài ma trận bắt buộc.
- Điểm phủ tình huống ghi nhận đã thực hiện kích thích và kiểm tra, kể cả khi DUT trả sai. Kết luận đúng sai xem log. Ma trận dùng chỉ số i = 24 × b + f, b từ 0 đến 6. Mỗi cặp có bốn nhánh TX, RX danh định, RX −2%, RX +2%.

## Hồi quy chính theo mục 8.3

| Test · mục | Tính năng và kích thích | Giá trị cần quan sát và thời điểm | Điểm phủ |
|---|---|---|---|
| reset · 1,2,5 | Kéo presetn xuống ngoài cạnh clock, nhả reset, đọc đủ bảy địa chỉ | Trong reset và ngay lúc nhả, tx/rts_n/pready=1, irq/pslverr=0. Sau nhả khi RX trống và bật, rts_n=0. Tại A, STAT=1, BAUD=900D, còn lại 0 | hard_reset |
| regs · 5,6.1 | Ghi rồi đọc TXDATA, CFG, IER với bit rfu=1 và mọi pstrb | Tại A đọc liền sau, chỉ byte được chọn đổi, mặt nạ lần lượt FF, 7F, 07. STAT[5:4] phản ánh CFG[6:5] | rw_mask |
| regs · 5.3–4 | Ghi BAUD theo lane, thử CTRL với bit dự trữ và strobe bị chặn, đọc lại | BAUD giữ byte không chọn, 16 bit cao bằng 0. CTRL đọc 0, lệnh bị che không đổi STAT hay BAUD | lane_ctrl |
| regs, flow · 6 | Truy cập kế tiếp không chèn idle, thay đổi dữ liệu ở setup | pready=1, không lỗi ngoài A, dữ liệu ghi đúng từ lần đọc sau, tín hiệu ổn định qua access | apb_ok |
| regs · 6.2 | Đọc và ghi địa chỉ ngoài bảng, lệch hàng, pstrb=0 | E1 tại A, prdata=0 khi đọc, trạng thái đã ghi giữ nguyên | err_e1 |
| regs · 6.2 | Ghi RXDATA, STAT, kể cả strobe rỗng | E2 tại A, không đổi dữ liệu và cờ | err_e2 |
| flow · 6.2 | Chờ CTS, ghi TXDATA hoặc start_tx, thử che byte 0 | E3 tại A khi byte 0 được chọn và có lệnh, không đổi TXDATA hay xếp thêm khung. Che byte hoặc start=0 thì không lỗi | err_e3 |
| flow · 6.2 | Trong TX và trong RX ghi CFG byte 0 hoặc BAUD byte 0/1, thử chỉ ghi rfu | E4 tại A với lane hữu hiệu. Đọc sau giữ cấu hình. Ghi chỉ rfu hoặc pstrb=0 hợp lệ | err_e4_tx, err_e4_rx |
| regs · 5.3,6.2 | Ghi BAUD toàn phần và từng byte làm div_int=0, thử biên div_int=1 | E5 tại A nếu giá trị ghép sai, giữ BAUD cũ. Giá trị biên hợp lệ | err_e5 |
| frames · 3.1,3.3,5.3 | Phát cả 168 cấu hình, đối tác cho phép CTS | tx đúng start, N bit, parity và mọi stop tại tâm bit. STAT.tx_done hạ sau start, lên cuối stop cuối trong 2 chu kỳ. Kiểm tra trực tiếp STAT ở giữa stop cuối và đọc lại sau 3 clock kể từ cuối khung. Đo cạnh, thời gian trung bình sai tối đa 1% | tx_matrix[i] |
| frames · 3.1–2 | Thu cùng 168 cấu hình ở ba độ lệch | Sau stop, STAT=03, rts_n=1, RXDATA đúng N bit, các bit cao 0, sau đọc STAT=01 và rts_n=0 | rx_nom[i], rx_slow[i], rx_fast[i] |
| rx · 3.2 | Xung thấp ngắn hơn 0,4T, trả cao trước giữa start | Trong và sau khoảng một khung không xuất hiện busy, done hay lỗi, rts_n giữ 0 | glitch |
| rx · 3.2,5.5 | Lấy mẫu STAT liên tiếp ở start và stop | busy lên quanh giữa start, xuống cùng done quanh giữa stop cuối. Cho phép trễ đồng bộ đầu vào, pha tick và độ phân giải APB như ghi bên dưới | busy |
| rx · 3.2,5.5 | Đảo parity. Kéo thấp stop duy nhất, stop đầu hoặc cuối của khung hai stop | STAT[2] hoặc [6] bật sau khung, dữ liệu vẫn đúng. Đọc STAT hai lần giữ cờ. Đọc RXDATA xoá cờ từ chu kỳ tiếp | bad_parity, stop_one, stop_first, stop_last |
| rx · 3.2,3.4 | Hai khung liền nhau khi chưa đọc, dữ liệu khác nhau | Sau khung thứ hai STAT=83, rts_n=1, trả byte cũ. Đọc xong STAT=01, rts_n=0 | overrun |
| flow · 3.3 | Giữ cts_n=1 lúc start rồi hạ, nâng lại giữa khung | tx giữ 1 và tx_done=0 trong lúc chờ, phát hết một khung đúng sau khi cho phép | cts |
| flow · 3.2–4 | Tắt TX và RX bằng CFG rồi thử phát và nhận | Không lỗi khi start, tx và rts_n giữ 1, STAT=31, không nhận ký tự | disabled |
| flow · 3.5,5.4,6.2 | Reset mềm giữa TX kèm start, và giữa RX | Không lỗi tại A. Trong cửa sổ reset rts_n lên 1. Chậm nhất A+2 tx=1, cờ ngắt về 0. Kiểm tra reset thanh ghi từ chu kỳ thứ ba, không còn khung dở | soft_tx, soft_rx |
| irq · 7 | Lần lượt chọn IER[0], [1], [2], đổi mask khi cờ đã bật, xoá nguồn | irq theo OR các nguồn được phép trong tối đa 2 chu kỳ. Thử tx_done, rx_done, parity_err, frame_err, overrun và mask 0 | irq_tx, irq_rx, irq_parity, irq_frame, irq_overrun |
| random · 1,3,5,7 | Chọn có ràng buộc f, b, hai byte và sai lệch từ seed, truyền thu đồng thời | Giải mã TX và kiểm RX độc lập, kiểm tra dữ liệu, STAT và rts_n sau khi cả hai kết thúc | duplex |
| repro · 3.1,3.3,5.1 | Ghi và đọc 96, phát 96 ở 8N1 rồi 00 ở 8N2 | prdata=96 ở A. TX giải mã đúng hai byte. Trong stop thứ hai STAT[0]=0 và irq=0 khi IER=1 | Dùng lại read_seen, observed_low và các phép đo TX |
| decode · 5–6 | Tất cả 4.089 địa chỉ không hợp lệ, đọc một lần và ghi với cả 16 pstrb | E1 tại A, đọc trả 0, cuối vòng các thanh ghi còn mặc định | address_space |
| decode · 5.3,6.2 | Ghi lần lượt 65.536 giá trị thấp của BAUD rồi ghép 256 cặp byte với từng strobe | E5 khi phần nguyên sau ghép bằng 0. Tại lần đọc kế tiếp giữ giá trị hợp lệ cuối cùng nếu lỗi | baud_space, merge_masks |
| decode · 5.1–2 | 128 giá trị CFG và mẫu IER cho từng strobe. Ghi đọc 256 byte TXDATA | Tại A đọc, rfu bằng 0, CFG và IER theo mặt nạ. STAT và rts_n phản ánh trạng thái tắt RX. TXDATA trả đúng byte | merge_masks, tx_bytes |
| locks · 3.5,6.2 | TX chờ, RX bận, cả hai. Ghi đủ bảy địa chỉ với 16 mẫu strobe. Thử CTRL=101 khi TX chờ CTS | Tại A đối chiếu E2–E4 bằng mô hình. Kiểm tra CFG, BAUD, STAT và dữ liệu phát sau khi nhả CTS. Byte 1 chọn reset ưu tiên start | busy_strobes[16×(state−1)+s], reset_strobe[s] |
| bytes · 1,3 | Truyền song công 256 byte × 24 dạng tại 115200. Byte phía đối tác bằng 255 trừ byte phía DUT | So N bit tại tâm từng ký hiệu TX, parity và stop. Sau mỗi cặp kiểm STAT, RXDATA, rts_n và xoá cờ | all_formats[f], all_bytes[v], log ghi nhận đủ 6144 cặp |
| stream · 3.2–4 | Hai khung 81 và 7E liên tiếp ở +2%, 168 cấu hình. Đọc sau khi rts_n lên, trước khung sau | Hai lần RXDATA đúng N bit, không overrun, IRQ nguồn RX có hiệu lực sau khung đầu | back_to_back[i] |
| sources · 5.5,7 | 2 trạng thái TX × 9 trạng thái RX × 8 mask. RX trống hoặc có dữ liệu với 8 tổ hợp parity, frame, overrun | Trong hai clock sau ghi IER, irq bằng OR các nguồn được phép. Sau đọc RXDATA chỉ còn nguồn TX nếu được bật | irq_combinations[72×active+8×group+mask] |
| boundaries · 3.2 | Nhiễu 0,39T với 8 pha × 7 tốc độ, nhiễu kép. Thử các vị trí stop sai và parity sai trên 24 dạng | STAT=01 sau nhiễu. Sau khung lỗi, đúng cờ, byte và ngắt lỗi. Đọc RXDATA phải xoá lỗi | noise_phase[8×b+phase], paired_noise, rx_errors[f] |
| boundaries · 3.3,5.4 | Thử 24 dạng với tx_dis, pstrb[0]=0, start=0 hoặc CTS chưa cho phép | Không có cạnh TX trong một khung, tx=1. tx_done và IRQ nguồn TX chỉ hạ khi đang chờ CTS. Sau huỷ hoặc bật lại, theo dõi thêm hai bit để phát hiện phát trễ | quiet_tx[4×f+mode] |
| recovery · 1,3.5 | Reset cứng và mềm ở start, data, parity, stop hoặc chờ CTS. Dùng khung 8E1 dữ liệu 00 với stop thấp, cắt tại vị trí cần thử. Thử reset khi có lỗi RX | Đúng mặc định sau reset, STAT=01 và tx/rts_n/irq=1/0/0 sau thêm 120 µs, không còn tác dụng phụ | reset_phase[5×kind+slot], reset_errors |
| malformed · 3.2,7 | Test con thay mẫu bằng BadFrame. Mỗi seed sinh 64 khung sai parity, tuỳ chọn sai stop | IRQ lỗi lên sau khung. STAT[2]=1, STAT[6] đúng vị trí lỗi đã cấy. Đọc RXDATA trả byte và xoá cờ | bad_blueprint[0..2] |
| extended · 5.3 | Thử thêm 230400/D006, 460800/6003, 921600/B001, mỗi tốc độ 24 dạng | Kiểm tra TX và RX ở tốc độ danh định. Ghi riêng dấu hiệu ở tốc độ mở rộng, chỉ kết luận lỗi bắt buộc khi tái hiện được trong miền bắt buộc | optional_rates[24×(b−7)+f] |

## Đối chiếu coverage

Ngoài 27 điểm tình huống và 672 điểm ma trận, 53 điểm lấy mẫu trực tiếp tại A. Gồm 16 điểm `gen_status_bits` (mỗi cờ bằng 0 và 1), 16 `gen_byte_lanes`, 14 `gen_registers` (địa chỉ đọc và ghi), 5 phản hồi lỗi `invalid_addr`, `read_only`, `tx_locked`, `cfg_locked`, `invalid_div` và hai mức `irq_asserted`, `irq_cleared`. Trong báo cáo Questa, nhãn khối tạo có tiền tố `gen_`. Ví dụ `gen_matrix[i]/tx_matrix` tương ứng với tx_matrix[i] trong bảng. Test và cover property dùng chung mã `Cov…` khai báo trong [uart_pkg.sv](tb/common/uart_pkg.sv).

Các ca mở rộng bổ sung 923 điểm, tổng cộng 1.675. Mỗi điểm tình huống đánh dấu đã chạy phép kiểm. Bảng [kết quả hồi quy](../Uart-archive-433/logs/summary.md) cho biết giao dịch nào cho sai khác. Test có lỗi vẫn có thể chạm đủ điểm phủ.

## Tiêu chí hoàn tất

- Chuỗi có trạng thái phải đủ 65.536 bước, bao phủ 24 tình huống H00–H23, không vi phạm assertion và tái hiện được khi chạy lại cùng seed.

- G01–G20 phải có đủ 20 kết quả, 20 VCD và 8.923 tọa độ, không thiếu hoặc lặp. Đọc [báo cáo SVA riêng](../Uart-archive-433/coverage/edges.txt) cùng [bảng từng nhóm](../Uart-archive-433/logs/edges/summary.md). Không cộng 20 điểm nhóm vào 1.675 điểm của UCDB chính.

- Chạy các test định hướng một lần với seed 1 và cả hai test ngẫu nhiên với seed 1, 17, 4356. Mỗi lần phải có đúng một dòng RESULT. Đối chiếu số giao dịch phát và nhận, các mailbox còn chờ và timeout 2 giây mô phỏng cho từng test.
- Kiểm tra 7 assertion trong [coverage.sv](tb/env/coverage.sv) về pready, setup, access, giữ ổn định, kết thúc, cửa sổ lỗi và pstrb đọc. Đối chiếu mọi sai khác với VCD và giá trị chuẩn. Giữ riêng sai khác chưa phân loại.
- Mục tiêu trên slide tuần 8 là ít nhất 95% bin chức năng và 95% câu lệnh, nhánh. Báo cáo phần mã chỉ áp dụng cho testbench biên dịch với `+cover=bs`. Không suy ra độ phủ bên trong lõi đã mã hóa. Kết luận DUT đạt cần không còn sai khác bắt buộc.

## Quét bổ sung theo từng tổ hợp

[DeepTest](tb/tests/deep_test.sv) kế thừa [ApbTest](tb/tests/apb_test.sv) và dùng chung [TestBase](tb/tests/test_base.sv) với bộ chính. Giữ nguyên chu kỳ 40 ns, 16 cổng DUT và phép so sánh của scoreboard. Tách từng nhóm thành nhiều phần để mỗi lần mô phỏng nằm trong watchdog. [Bộ kiểm tra log](tools/deep_audit.py) đối chiếu từng dòng POINT với tập tổ hợp phải có, kiểm tra duy nhất, đếm giao dịch và đối chiếu với RESULT. Với `payload`, `skew`, `flags`, `monte` và `isolate`, số khung RX trong `WRAP` phải bằng số dòng `POINT` của từng phần. Các số này độc lập với 1.675 điểm SVA của lần hồi quy cơ sở.

| Test · mục | Kích thích và số tổ hợp | Kỳ vọng và thời điểm | Khóa dòng POINT |
|---|---|---|---|
| payload · 1,3,5.3 | 24 dạng × 7 tốc độ × 256 byte = 43.008 khung song công. RX nhận 255−v | TX phát N bit thấp của v và đúng parity, stop. Sau khung, STAT=03, dữ liệu RX đúng sau khi cắt N bit, đọc xong STAT=01 | f, b, v |
| isolate · 5.1,6.2 | 8E1, 115200 baud, 16 strobe × 256 byte = 4.096 cặp khung. Phát v XOR FF, nhận (v+73) mod 256. Ghi thử RXDATA và STAT, ghi TXDATA theo strobe, thử ghi tiếp lúc chờ CTS | So dữ liệu đọc ở A với byte đã ghép. Kiểm lỗi E2, E3 và cờ. So cả hai byte TX với đặc tả. Kiểm tra thêm XOR của hai byte trên dây bằng XOR của hai byte kỳ vọng để tách ảnh hưởng đảo bit chung | strobe, v, byte ghép |
| readback · 5.1,5.5,6.1 | 8N1, 115200 baud. Giữ TXDATA=96, đọc 5 lần trước nhận và hai bên mỗi lần đọc RXDATA với byte 49, 37. Sau đó vét cạn 256 byte RX × 256 byte TX khi RX chưa đọc | Từng lần đọc 00 phải trả byte TX vừa ghi. Đọc 00 không được xoá cờ RX. Kiểm STAT và IRQ trước và sau đọc 04. Lưu dữ liệu thực của cả 65.536 lần đọc, kiểm tra độc lập VCD của 5 lần đầu | 0, bước, byte RX hoặc 1, byte RX, byte TX. Trường cuối của ma trận ghi prdata |
| restart · 3.1,3.3,5.2 | 168 cấu hình, IER=1, TXDATA=FF. Đợi IRQ, đọc STAT xác nhận tx_done rồi ghi CTRL=1 để phát tiếp cùng byte | Đo từ cạnh xuống start thứ nhất đến start thứ hai, tối thiểu bằng độ dài khung cấu hình. Kiểm khung thứ hai bằng monitor. Tách riêng từng lệnh CTRL và cạnh start trên VCD để đối chiếu | f, b, 0 |
| skew · 3.2 | 401 độ lệch tốc độ từ −2,00% đến +2,00% cách 0,01 điểm phần trăm × 168 cấu hình = 67.368 khung | Dùng chu kỳ 10⁹ / (baud × (1 + bp/10000)) ns. Khi kết thúc khung, IRQ nguồn RX phải bật, không có cờ lỗi. Kiểm tra dữ liệu và IRQ sau khi đọc | f, b, bp |
| cts · 3.3 | 115200 baud. Chờ CTS với độ trễ thay đổi rồi nâng cts_n tại từng vị trí pclk tính từ cạnh start trong cả 24 dạng = 50.344 vị trí | Trước khi được phép phát, tx=1, STAT=0. Sau khi bắt đầu, dữ liệu, số bit, thời điểm kết thúc không được phụ thuộc cạnh CTS. Đọc STAT và kiểm IRQ sau khung | f, 6, k |
| resetpos · 1,3.5,5.4 | 24 dạng × 217 clock/bit tại 115200 baud. Mỗi vị trí k thử một reset cứng và một lệnh reset mềm kèm start, tổng 100.688 lần | Reset cứng trong chu kỳ k. Reset mềm bắt đầu setup tại sườn xuống trong k, chốt ở k+2 sau hai pha APB. Kiểm tra thời điểm chốt, tx, irq, mặc định bảy thanh ghi và trạng thái sau thêm 10 clock | f, loại reset, k |
| flags · 3.2,3.4,7 | 24 dạng × 7 tốc độ × 8 pha start × 2 pha đọc STAT = 2.688 khung | Quanh tâm start và stop cuối, đọc STAT mỗi 2 clock. Với B là độ rộng bit (ns), cửa sổ từ −ceil(B/16)−40 ns đến +320 ns. STAT chuyển 01→09→03. Kiểm tra chênh lệch rts_n, irq và lần đọc đầu thấy rx_done không quá 80 ns. Kiểm tra cờ sau đọc RXDATA | f, b, pha |
| monte · 3,5 | Seed 1000–1095, mỗi seed 64 lượt song công. Luân phiên FrameTxn và BadFrame = 6.144 lượt | TX so theo ký tự gốc. RX có đúng parity_err và frame_err đã cấy, xử lý dữ liệu bình thường và xoá cờ khi đọc | seed, chỉ số, f |

Mỗi nhóm kiểm toàn bộ các trục ghi cùng một dòng. Các nhóm không nhân chéo với nhau. Chẳng hạn, ở mỗi điểm quét lệch tốc độ dùng một byte thay đổi theo công thức, không quét lại 256 byte. Hai nhóm quét từng chu kỳ dùng tốc độ bắt buộc cao nhất. Điểm k cuối có thể rơi sau lúc DUT thực tế đã báo xong sớm do U03.

## Kiểm tra chuyên sâu APB4

[ApbTest](tb/tests/apb_test.sv) dùng lại driver, monitor và scoreboard. Mỗi dòng `POINT apb phần x y` định danh một ca trong [bảng APB](../Uart-archive-433/logs/deep/apb.md). [Công cụ đối chiếu](tools/apb_audit.py) kiểm tra tập khóa, log, số giao dịch chọn UART, các trường bus khi truy cập và các ca đặc biệt trong VCD. Các điểm này được tính riêng với coverage UCDB. Giá trị địa chỉ và thanh ghi trong bảng dùng hệ hex.

| Phần · mục | Kích thích | Kiểm tra |
|---|---|---|
| 0 · 5, 6 | 10 địa chỉ × 17 kiểu giao dịch khi PSEL UART bằng 0. Thêm 32 mẫu PWDATA có một bit 1 khi đọc, PSTRB=0 | PENABLE dùng chung, PSEL giữ nguyên từ setup đến access. UART không báo lỗi, không xóa cờ hoặc phát tự động khi không được chọn. Đọc không phụ thuộc PWDATA |
| 1 · 5.5, 6.2 | E1 tại 4.089 địa chỉ × 17 kiểu, E2 tại hai địa chỉ × 16 mask. RX chứa 59 kèm parity_err, frame_err và overrun | Mỗi truy cập phải báo lỗi. Đọc sai địa chỉ trả 0. Ngay sau từng truy cập đọc STAT=C7, CFG=1B, BAUD=201B, IER=04. Kiểm IRQ, RTS và TX. Cuối chuỗi đọc RXDATA và phát lại byte đã ghi |
| 2 · 5.3, 6.2 | 4 BAUD ban đầu × 16 mask × 16 phần phân số × 4 tổ hợp phần nguyên | E5 tính theo giá trị ghép, khi lỗi giữ cả phần nguyên và phần lẻ. Kiểm tra cả CFG, IER, STAT |
| 3 · 3.3, 6.2 | Ngay sau start_tx, ở start, giữa dữ liệu, giữa stop của 8N1. Mỗi pha thử 4 lệnh TXDATA, CTRL, CFG, BAUD × 16 mask | Đối chiếu E3/E4 và thanh ghi. Phát lại không nạp TXDATA để kiểm tra cả byte tiếp theo |
| 4 · 3.2, 5.5 | Hai khung 8E1, mỗi khung có 4 tổ hợp lỗi parity và stop, sau đó thử 4 tổ hợp tắt TX/RX | Khi tràn, dữ liệu và cờ lỗi thuộc byte đầu. Ghi RO bị từ chối. Đọc RXDATA xoá cờ, RTS tuân theo rx_dis |
| 5 · 5.5, 6.2 | 41 sườn quanh mỗi mốc kết thúc TX, đầu và cuối rx_busy. Chạy lại sau reset với cùng pha, thay lần đọc STAT bằng một trong 5 lệnh ghi | Kiểm sườn chốt trùng mốc tương đối, so E3/E4 với trạng thái lần đối chứng tại sườn đó. Đòi hỏi hai đầu mỗi cửa sổ có trạng thái ngược nhau. Đây là kiểm tra tính nhất quán giữa STAT và khóa ghi |
| 6 · 3.2, 5.5 | 16 cặp mẫu lỗi RX. Mỗi cặp dùng 1 lượt đo mốc rts_n và 8 lượt đọc RXDATA ở −4…−1, +1…+4 clock so với mốc đó | Đọc trước thì còn byte mới, đọc sau thì giữ byte cũ đến lúc đọc. Đối chiếu cờ lỗi, IRQ và RTS. Bỏ sườn trùng hoàn tất vì đặc tả không quy định |
| 7 · 3.5, 5.4, 6 | Khi TX chờ CTS, ghi reset hoặc reset kèm start. Lệnh đầu sau reset có 6 địa chỉ × 16 mask | Setup tại A+3 và chốt A+4. Kiểm lỗi và kết quả trên bảy thanh ghi, IRQ, RTS, TX |
| 8 · 5, 6 | 7 địa chỉ hợp lệ và 02C. Mỗi địa chỉ có 1 lệnh đọc và 16 kiểu ghi với dữ liệu cố định theo địa chỉ. Vét đủ 136 × 136 cặp có thứ tự | Khoảng cách hai sườn chốt là 80 ns. Mô hình cập nhật theo từng lệnh, kiểm PRDATA, PSLVERR, CFG, BAUD, IER, CTRL, STAT và cổng. CTS chặn TX, không có khung RX |
| 9 · 3.4, 5.2, 5.5, 7 | Thử 16 mask CFG, IER và đọc RXDATA khi có 8 tổ hợp cờ nhận | So RTS và IRQ sau setup và trước A 1 ps. Sau A kiểm RTS, STAT và thời hạn IRQ |

## Giới hạn quan sát

Đo cờ qua STAT cách nhau tối thiểu hai chu kỳ. Điểm xác nhận start và lấy mẫu stop nội bộ không xuất hiện ở cổng. Ở 115200 baud dùng tâm dự đoán 4340 và 82460 ns với cửa sổ từ −560 đến +800 ns để tính đến pha một tick, đồng bộ và độ trễ đọc. Không suy diễn chính xác số tầng đồng bộ hoặc khẳng định đã chứng minh giới hạn hai chu kỳ từ một mẫu nội bộ. Khi đo thời gian TX, dùng cạnh tx nhìn thấy được và ngắt chỉ bật nguồn tx_done để suy ra cuối stop. Không dùng trường hợp đọc RXDATA đúng lúc nhận xong, tắt RX trong nửa đầu start hay khuyến nghị lấy đa số ba mẫu để kết luận lỗi. Không thay đổi CFG giữa khung để tắt TX vì E4 cấm ghi đó.
