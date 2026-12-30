# Blockchain Lab 3 — SpeedRunEthereum (Challenges 0–5 + Extended DEX Demo)

- **MSSV:** `23120058`
- **Repository:** https://github.com/Long2108/blockchain_lab3
- **Platform:** https://speedrunethereum.com/

## Cấu trúc thư mục

| Thư mục | Challenge | Contracts chính | Trạng thái mã nguồn |
| --- | --- | --- | --- |
| `challenge-0-tokenization/` | Challenge #0: Tokenization (Simple NFT) | `YourCollectible.sol` | Hoàn thành |
| `challenge-1-crowdfunding/` | Challenge #1: Decentralized Staking / Crowdfunding | `CrowdFund.sol`, `FundingRecipient.sol` | Hoàn thành |
| `challenge-2-token-vendor/` | Challenge #2: Token Vendor (ERC-20) | `YourToken.sol`, `Vendor.sol` | Hoàn thành |
| `challenge-3-dice-game/` | Challenge #3: Dice Game (On-chain Randomness Exploit) | `DiceGame.sol`, `RiggedRoll.sol` | Hoàn thành |
| `challenge-4-dex/` | Challenge #4: Build a DEX (AMM `x * y = k`) | `Balloons.sol`, `DEX.sol`, **`DEXExtended.sol`** | Hoàn thành + Mở rộng |
| `challenge-5-oracles/` | Challenge #5: Oracles (Whitelist, Staking, Optimistic) | `WhitelistOracle.sol`, `StakingOracle.sol`, `OptimisticOracle.sol` | Hoàn thành |

> **Lưu ý:** Mỗi thư mục giữ nguyên cấu trúc chính thức của `scaffold-eth/se-2-challenges` (`extension/packages/hardhat/contracts`, `deploy`, `test`).

## Phần mở rộng (Báo cáo nhóm — Challenge #4: DEX)

Ngoài contract `DEX.sol` cơ bản theo yêu cầu SpeedRunEthereum, thư mục `challenge-4-dex/extension/packages/hardhat/contracts/DEXExtended.sol` triển khai thêm:

1. **Slippage Protection:** `minTokenOutput`, `minEthOutput`, `maxTokenDeposit`, `minLiquidity`.
2. **Transaction Deadline:** modifier `ensureDeadline(deadline)` chống giao dịch treo lâu bị sandwich / giá bất lợi.
3. **Configurable Swap Fee:** `feeBps` (mặc định `30 bps = 0.30%`, giới hạn tối đa `100 bps = 1.00%`).
4. **ReentrancyGuard:** bảo vệ mọi hàm thay đổi trạng thái swap/liquidity.
5. **Minimum Liquidity Lock:** khóa `1000 wei` LP vào `address(0)` khi `init()` để chống inflation attack.
6. **On-chain Analytics & Quotes:** `getReserves()`, `getSpotPriceTokenPerEth()`, `quoteEthToToken()`, `quoteTokenToEth()`, thống kê volume và tổng phí.

## Hướng dẫn chạy kiểm thử & deploy lên Sepolia để nộp SpeedRunEthereum

```bash
# 1. Khởi tạo Scaffold-ETH 2 với extension tương ứng (ví dụ Challenge 4)
npx create-eth@latest -e scaffold-eth/se-2-challenges:challenge-dex

# 2. Chép contract đã hoàn thiện từ repo này sang packages/hardhat/contracts/
# 3. Chạy local chain, deploy và chạy test
yarn chain
yarn deploy
yarn test

# 4. Deploy lên Sepolia và xuất bản frontend
yarn generate
yarn deploy --network sepolia
yarn verify --network sepolia
yarn vercel
```

Sau khi deploy và submit từng challenge trên https://speedrunethereum.com/, chụp màn hình xác nhận submission và đính kèm vào báo cáo cá nhân `23120058.pdf`.
