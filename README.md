# APB-UART · Bộ kiểm thử 433 lượt

[Kế hoạch kiểm chứng 433 lượt](testplan.md) · [Báo cáo bài tập lớn ET4356 (Word, 43 trang)](output/Bao_cao_BTL_ET4356_APB_UART_chi_tiet.docx)

## Chuẩn bị sau khi clone

Đặt hai tệp DUT gốc `apb_uart.v` và `apb_uart_core.svp` từ gói bài tập ET4356 vào cùng thư mục với `run.sh`. Git bỏ qua hai tệp này, tài liệu gốc của học phần, mẫu Word, cấu hình trợ lý và kết quả mô phỏng.

Các liên kết bắt đầu bằng `../Uart-archive-433/` trong kế hoạch chỉ dùng khi có bản lưu cục bộ nằm cạnh thư mục dự án. Bản lưu chứa đặc tả, bài giảng, báo cáo lỗi và bằng chứng của lần chốt 433 lượt. Có thể chạy kiểm thử mà không cần thư mục lưu này.

Mở Ubuntu-22.04 trong WSL tại thư mục gốc của repo. Cần Questa, Bash, Make và Python 3.10 trở lên. Script tự nạp `~/questa/questa-env.sh` nếu cần.

```bash
make test TEST=reset SEED=1
make test TEST=repro SEED=1
make full
```

`reset` kiểm tra môi trường. `repro` tái hiện ba lỗi trong 88 phép kiểm. `make full` chạy bốn bộ tuần tự và đối chiếu kết quả. Có thể chạy riêng từng bộ.

| Lệnh | Phạm vi | Số lượt |
|---|---|---:|
| `bash scripts/regression.sh` | 17 test chính và 4 lượt khác seed | 21 |
| `bash scripts/edges.sh all` | G01–G20 | 20 |
| `bash scripts/state.sh all` | 128 seed × 512 bước | 128 |
| `bash scripts/deep.sh all` | Quét sâu, gồm 10 lượt APB | 264 |

Muốn tái hiện một ca, dùng `bash scripts/edges.sh g18`, `bash scripts/state.sh 10013 512` hoặc `bash scripts/deep.sh apb 8 8`. Biến `JOBS` điều chỉnh số tiến trình của `scripts/state.sh` và `scripts/deep.sh`. Lệnh `bash run.sh +TEST=all +SEED=1` chỉ chạy 17 test chính.

## Tổ chức 16 file SystemVerilog

| Vị trí | Nội dung |
|---|---|
| [tb/tb_top.sv](tb/tb_top.sv) | Nối 16 cổng DUT, tạo clock và chọn lớp test |
| [tb/common/uart_pkg.sv](tb/common/uart_pkg.sv) | Hằng số, kiểu dữ liệu, giao dịch APB và UART |
| [tb/agent/](tb/agent/) | Mỗi giao thức có một file chứa interface, driver và monitor. Driver và monitor là hai lớp riêng |
| [tb/env/](tb/env/) | Môi trường và generator, mô hình tham chiếu, scoreboard, assertion và coverage |
| [tb/tests/](tb/tests/) | TestBase và 7 file kịch bản. StateGenerator và StateTest nằm trong [state_test.sv](tb/tests/state_test.sv) |

[Danh sách biên dịch](scripts/questa.sh) dùng `vlog -sv -mfcu` để các file testbench cùng thấy `import uart_pkg::*;`. DUT được biên dịch riêng. Bộ `state` dùng 10 file, các bộ còn lại dùng 11 file mỗi bộ. Khi thêm test, cập nhật danh sách biên dịch, [kế hoạch](testplan.md) và [bảng tra mã nguồn](tools/debug_report.py).

## Đọc kết quả

Script tạo `logs/` và `coverage/` khi chạy. Sau cả bốn bộ, `make audit` kiểm tra lại bằng chứng và tạo `logs/debug.md`. Tìm `test`, `seed`, `part` nếu có, `seq` và `rule` để xác định phép kiểm sai.

DUT hiện có 3 lỗi đã xác nhận. U01 là đọc TXDATA trả byte RX, U02 là TX đảo bit dữ liệu, U03 là TX báo xong sớm ở chế độ hai stop. Mốc đối chiếu của 433 lượt là 172 PASS, 261 FAIL, 15.972.847 phép kiểm và 307.861 lần sai.

Script mô phỏng trả 1 khi có sai khác. `make full` vẫn chạy các bộ tiếp theo và báo lỗi cuối lệnh nếu có FAIL. Nếu dừng giữa chừng, kiểm tra log biên dịch và mô phỏng. GNU Make có thể trả 2 khi một lệnh con thất bại.
