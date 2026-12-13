/* 由 regmap.yaml 生成，勿手改。 */
#ifndef SERDES_H
#define SERDES_H

#define SERDES_BASE 268533760
#define SERDES_CTRL 0x0000  /* serdes enable, loopback, 8b/10b and PRBS control */
#define SERDES_TXDATA 0x0004  /* transmit 8-bit data word */
#define SERDES_RXDATA 0x0008  /* received 8-bit data word and K-char flag */
#define SERDES_STATUS 0x000c  /* comma lock and PRBS error counter */
#define SERDES_ERR_CLR 0x0010  /* clear PRBS / decode error counter */

#endif
