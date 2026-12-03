# 设备协议记录

本文记录Xiaomi Pad 9 Pro Max在DP-in模式下通过USB暴露的HID接口与报文格式，依据本机`ioreg`、`hidutil`与固件实测结果整理。

## USB设备身份

已核实的VID/PID：`0x2717:0x2d05`（未开USB调试）与`0x18d1:0x2d05`（开启USB调试/ADB）。

USB配置包含以下接口：
- `Interface 0`：未开调试时为class 6/subclass 1/protocol 1接口；开启调试时为`ADB Interface`（class `0xFF`/subclass `0x42`/protocol `0x01`）。
- `Interface 1`：键鼠复合HID（133字节描述符，见`Fixtures/xiaomi-2717-2d05-keyboard-mouse.hex`），Report 1为键盘、Report 2为三键相对鼠标。MiPad2Mac不接管此接口。
- `Interface 2`：触控笔/触控屏HID（由平板端`/odm/bin/vendor.xiaomi.usb.dp-service`通过ConfigFS `hid.usb1`创建）。

## Mac分支与多指触控分支

平板端`vendor.xiaomi.usb.dp-service`在进入DP-in时会读取`/sys/devices/platform/mca_strategy_pd_auth/adapter_svid`：

- 读到Apple SVID（`0x05ac`，十进制`1452`）时进入`is_mac=1`分支，`hid.usb1`仅写入**107字节纯笔描述符**（`Fixtures/xiaomi-2717-2d05-pen.hex`），不向Mac上报手指触摸。
- 读取不到`0x05ac`时进入`is_mac=0`（Windows/Android）分支，`hid.usb1`写入**914字节多指触控+触控笔组合描述符**（`Fixtures/xiaomi-18d1-2d05-touch-pen.hex`），同时上报10指多点触控与触控笔报文。

对于已Root并开启USB调试的平板，MiPad2Mac在内存`tmpfs`中复制原版`vendor.xiaomi.usb.dp-service`，仅将路径字符串`adapter_svid`改1字节为`adapter_svi0`后`bind-mount`覆盖回去，即可在不修改`/odm`分区、不影响PD快充的前提下解锁914字节组合描述符，重启平板自动还原。

## Report ID 3：触控笔（10字节）

107字节纯笔描述符与914字节组合描述符中的Report ID 3格式完全一致，顶层Usage Page `0x0d`/Usage `0x02`（Pen），子集合Stylus `0x20`：

| 字节（含Report ID） | 内容 | 说明 |
| --- | --- | --- |
| 0 | Report ID = 3 | `85 03` |
| 1 bit 0 | Tip Switch | 笔尖接触 |
| 1 bit 1 | Barrel Switch | 笔杆按键位 |
| 1 bit 2 | Eraser | 橡皮擦位 |
| 1 bit 3 | In Range | 悬停/在范围内 |
| 1 bit 4–7 | 常量填充 | 固定为0 |
| 2–3 | X | 16位小端，0…32767 |
| 4–5 | Y | 16位小端，0…32767 |
| 6–7 | Tip Pressure | 16位小端，0…8191 |
| 8 | X Tilt | 有符号8位，-60…60 |
| 9 | Y Tilt | 有符号8位，-60…60 |

设备在抬笔重置时会发送`03 08 00 00 ff 7f 00 00 00 00`，解析器将其标记为无效坐标并沿用最后接触位置释放，避免光标跳到左下角。

## Report ID 1：多点触控（62字节，仅914字节组合描述符）

顶层Usage Page `0x0d`/Usage `0x04`（Touch Screen），包含10个Finger子集合（`0x22`）及Feature Report ID 2（`ContactCountMax = 10`）：

| 字节（含Report ID） | 内容 | 说明 |
| --- | --- | --- |
| 0 | Report ID = 1 | `85 01` |
| 1+6i（i=0…9） | 标志位 | bit 0为Tip Switch，bit 1为In Range，高6位为0 |
| 2+6i | Contact ID | 0…9 |
| 3+6i…4+6i | X | 16位小端，0…32767 |
| 5+6i…6+6i | Y | 16位小端，0…32767 |
| 61 | Contact Count | 当前活动触点数，0…10 |

实测平板端转发延迟均值约0.1ms（106μs），触控笔与10指触控在同一HID接口上互不干扰。
