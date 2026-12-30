// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title DEXExtended
 * @notice Extended Constant-Product AMM (x * y = k) building on SpeedRunEthereum Challenge #4.
 * @dev Adds:
 *      - Slippage protection (minTokenOutput, minEthOutput, maxTokenDeposit, minLiquidity)
 *      - Transaction deadline modifier (prevents stale pending transactions)
 *      - Configurable swap fee in basis points (default 30 bps = 0.3%, max 100 bps = 1%)
 *      - ReentrancyGuard protection on state-changing swaps and liquidity operations
 *      - Minimum liquidity lock (1000 wei) on initial pool creation to prevent inflation attacks
 *      - On-chain quote / spot price / price impact view functions
 */
contract DEXExtended is Ownable, ReentrancyGuard {
    /////////////////
    /// Errors //////
    /////////////////

    error DexAlreadyInitialized();
    error DexNotInitialized();
    error InvalidEthAmount();
    error InvalidTokenAmount();
    error InsufficientLiquidity(uint256 available, uint256 required);
    error InsufficientOutputAmount(uint256 actual, uint256 minimum);
    error ExcessiveInputAmount(uint256 actual, uint256 maximum);
    error DeadlineExpired(uint256 deadline, uint256 currentTimestamp);
    error InvalidFeeBps(uint256 feeBps);
    error TokenTransferFailed();
    error EthTransferFailed();
    error ZeroAddress();

    //////////////////////
    /// Constants ////////
    //////////////////////

    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant MAX_FEE_BPS = 100; // 1.00% maximum swap fee
    uint256 public constant MINIMUM_LIQUIDITY = 1_000; // Locked forever on init

    //////////////////////
    /// State Variables //
    //////////////////////

    IERC20 public immutable token;
    uint256 public feeBps = 30; // Default 0.30% (same as Uniswap V2)
    uint256 public totalLiquidity;
    mapping(address => uint256) public liquidity;

    // Cumulative analytics for monitoring / demo dashboard
    uint256 public totalVolumeEth;
    uint256 public totalVolumeToken;
    uint256 public totalFeesEth;
    uint256 public totalFeesToken;

    ////////////////
    /// Events /////
    ////////////////

    event PoolInitialized(address indexed initializer, uint256 ethAmount, uint256 tokenAmount, uint256 lpMinted);
    event EthToTokenSwap(address indexed swapper, uint256 ethInput, uint256 tokenOutput, uint256 feeEth);
    event TokenToEthSwap(address indexed swapper, uint256 tokenInput, uint256 ethOutput, uint256 feeToken);
    event LiquidityProvided(
        address indexed provider,
        uint256 liquidityMinted,
        uint256 ethInput,
        uint256 tokenInput
    );
    event LiquidityRemoved(
        address indexed remover,
        uint256 liquidityWithdrawn,
        uint256 ethOutput,
        uint256 tokenOutput
    );
    event FeeUpdated(uint256 oldFeeBps, uint256 newFeeBps);

    ///////////////////
    /// Modifiers /////
    ///////////////////

    modifier ensureDeadline(uint256 deadline) {
        if (block.timestamp > deadline) {
            revert DeadlineExpired(deadline, block.timestamp);
        }
        _;
    }

    modifier initialized() {
        if (totalLiquidity == 0) {
            revert DexNotInitialized();
        }
        _;
    }

    ///////////////////
    /// Constructor ///
    ///////////////////

    constructor(address tokenAddr) Ownable(msg.sender) {
        if (tokenAddr == address(0)) revert ZeroAddress();
        token = IERC20(tokenAddr);
    }

    ///////////////////
    /// Admin /////////
    ///////////////////

    function setFeeBps(uint256 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) {
            revert InvalidFeeBps(newFeeBps);
        }
        uint256 oldFee = feeBps;
        feeBps = newFeeBps;
        emit FeeUpdated(oldFee, newFeeBps);
    }

    ///////////////////
    /// Pool Init /////
    ///////////////////

    function init(uint256 tokens) external payable nonReentrant returns (uint256 initialLiquidity) {
        if (totalLiquidity != 0) revert DexAlreadyInitialized();
        if (msg.value <= MINIMUM_LIQUIDITY) revert InvalidEthAmount();
        if (tokens == 0) revert InvalidTokenAmount();

        uint256 minted = address(this).balance;
        // Lock MINIMUM_LIQUIDITY to address(0) to protect against first-depositor inflation attack
        liquidity[address(0)] = MINIMUM_LIQUIDITY;
        initialLiquidity = minted - MINIMUM_LIQUIDITY;
        liquidity[msg.sender] = initialLiquidity;
        totalLiquidity = minted;

        if (!token.transferFrom(msg.sender, address(this), tokens)) {
            revert TokenTransferFailed();
        }

        emit PoolInitialized(msg.sender, msg.value, tokens, initialLiquidity);
        return initialLiquidity;
    }

    ///////////////////
    /// Pricing ///////
    ///////////////////

    /**
     * @notice Computes output amount for a constant-product swap using the current `feeBps`.
     *         yOut = (xIn * (10000 - feeBps) * yReserves) / (xReserves * 10000 + xIn * (10000 - feeBps))
     */
    function price(uint256 xInput, uint256 xReserves, uint256 yReserves) public view returns (uint256 yOutput) {
        if (xInput == 0) revert InvalidEthAmount();
        if (xReserves == 0 || yReserves == 0) revert DexNotInitialized();

        uint256 feeMultiplier = BPS_DENOMINATOR - feeBps;
        uint256 xInputWithFee = xInput * feeMultiplier;
        uint256 numerator = xInputWithFee * yReserves;
        uint256 denominator = (xReserves * BPS_DENOMINATOR) + xInputWithFee;
        return numerator / denominator;
    }

    function getReserves() public view returns (uint256 ethReserve, uint256 tokenReserve) {
        return (address(this).balance, token.balanceOf(address(this)));
    }

    function getLiquidity(address lp) public view returns (uint256) {
        return liquidity[lp];
    }

    /**
     * @notice Spot price of 1 ETH denominated in tokens (scaled by 1e18).
     */
    function getSpotPriceTokenPerEth() public view initialized returns (uint256) {
        (uint256 ethReserve, uint256 tokenReserve) = getReserves();
        return (tokenReserve * 1e18) / ethReserve;
    }

    /**
     * @notice Returns estimated output and price impact (in bps) for swapping ETH -> Token.
     */
    function quoteEthToToken(
        uint256 ethInput
    ) external view initialized returns (uint256 tokenOutput, uint256 priceImpactBps) {
        (uint256 ethReserve, uint256 tokenReserve) = getReserves();
        tokenOutput = price(ethInput, ethReserve, tokenReserve);

        uint256 idealOutput = (ethInput * tokenReserve) / ethReserve;
        if (idealOutput > tokenOutput) {
            priceImpactBps = ((idealOutput - tokenOutput) * BPS_DENOMINATOR) / idealOutput;
        }
    }

    /**
     * @notice Returns estimated output and price impact (in bps) for swapping Token -> ETH.
     */
    function quoteTokenToEth(
        uint256 tokenInput
    ) external view initialized returns (uint256 ethOutput, uint256 priceImpactBps) {
        (uint256 ethReserve, uint256 tokenReserve) = getReserves();
        ethOutput = price(tokenInput, tokenReserve, ethReserve);

        uint256 idealOutput = (tokenInput * ethReserve) / tokenReserve;
        if (idealOutput > ethOutput) {
            priceImpactBps = ((idealOutput - ethOutput) * BPS_DENOMINATOR) / idealOutput;
        }
    }

    ///////////////////
    /// Swaps /////////
    ///////////////////

    /**
     * @notice Swap ETH for ERC20 tokens with slippage protection and deadline.
     * @param minTokenOutput Minimum acceptable tokens out; reverts if actual < minTokenOutput.
     * @param deadline Unix timestamp after which the transaction reverts.
     */
    function ethToToken(
        uint256 minTokenOutput,
        uint256 deadline
    ) external payable nonReentrant initialized ensureDeadline(deadline) returns (uint256 tokenOutput) {
        if (msg.value == 0) revert InvalidEthAmount();

        uint256 ethReserve = address(this).balance - msg.value;
        uint256 tokenReserve = token.balanceOf(address(this));
        tokenOutput = price(msg.value, ethReserve, tokenReserve);

        if (tokenOutput < minTokenOutput) {
            revert InsufficientOutputAmount(tokenOutput, minTokenOutput);
        }

        uint256 feeEth = (msg.value * feeBps) / BPS_DENOMINATOR;
        totalVolumeEth += msg.value;
        totalFeesEth += feeEth;

        if (!token.transfer(msg.sender, tokenOutput)) {
            revert TokenTransferFailed();
        }

        emit EthToTokenSwap(msg.sender, msg.value, tokenOutput, feeEth);
        return tokenOutput;
    }

    /**
     * @notice Swap ERC20 tokens for ETH with slippage protection and deadline.
     * @param tokenInput Amount of ERC20 tokens to sell.
     * @param minEthOutput Minimum acceptable ETH out; reverts if actual < minEthOutput.
     * @param deadline Unix timestamp after which the transaction reverts.
     */
    function tokenToEth(
        uint256 tokenInput,
        uint256 minEthOutput,
        uint256 deadline
    ) external nonReentrant initialized ensureDeadline(deadline) returns (uint256 ethOutput) {
        if (tokenInput == 0) revert InvalidTokenAmount();

        uint256 tokenReserve = token.balanceOf(address(this));
        uint256 ethReserve = address(this).balance;
        ethOutput = price(tokenInput, tokenReserve, ethReserve);

        if (ethOutput < minEthOutput) {
            revert InsufficientOutputAmount(ethOutput, minEthOutput);
        }

        uint256 feeToken = (tokenInput * feeBps) / BPS_DENOMINATOR;
        totalVolumeToken += tokenInput;
        totalFeesToken += feeToken;

        if (!token.transferFrom(msg.sender, address(this), tokenInput)) {
            revert TokenTransferFailed();
        }

        (bool sent, ) = payable(msg.sender).call{ value: ethOutput }("");
        if (!sent) revert EthTransferFailed();

        emit TokenToEthSwap(msg.sender, tokenInput, ethOutput, feeToken);
        return ethOutput;
    }

    ///////////////////
    /// Liquidity /////
    ///////////////////

    /**
     * @notice Deposit ETH and proportional tokens into the pool with slippage protection and deadline.
     * @param maxTokenDeposit Maximum tokens the caller is willing to supply.
     * @param minLiquidity Minimum LP tokens the caller expects to receive.
     * @param deadline Unix timestamp after which the transaction reverts.
     */
    function deposit(
        uint256 maxTokenDeposit,
        uint256 minLiquidity,
        uint256 deadline
    ) external payable nonReentrant initialized ensureDeadline(deadline) returns (uint256 tokenDeposit) {
        if (msg.value == 0) revert InvalidEthAmount();

        uint256 ethReserve = address(this).balance - msg.value;
        uint256 tokenReserve = token.balanceOf(address(this));
        tokenDeposit = ((msg.value * tokenReserve) / ethReserve) + 1;

        if (tokenDeposit > maxTokenDeposit) {
            revert ExcessiveInputAmount(tokenDeposit, maxTokenDeposit);
        }

        uint256 liquidityMinted = (msg.value * totalLiquidity) / ethReserve;
        if (liquidityMinted < minLiquidity) {
            revert InsufficientOutputAmount(liquidityMinted, minLiquidity);
        }

        liquidity[msg.sender] += liquidityMinted;
        totalLiquidity += liquidityMinted;

        if (!token.transferFrom(msg.sender, address(this), tokenDeposit)) {
            revert TokenTransferFailed();
        }

        emit LiquidityProvided(msg.sender, liquidityMinted, msg.value, tokenDeposit);
        return tokenDeposit;
    }

    /**
     * @notice Withdraw proportional ETH and tokens by burning LP shares.
     * @param amount Amount of LP tokens to burn.
     * @param minEthOutput Minimum acceptable ETH received.
     * @param minTokenOutput Minimum acceptable tokens received.
     * @param deadline Unix timestamp after which the transaction reverts.
     */
    function withdraw(
        uint256 amount,
        uint256 minEthOutput,
        uint256 minTokenOutput,
        uint256 deadline
    ) external nonReentrant initialized ensureDeadline(deadline) returns (uint256 ethAmount, uint256 tokenAmount) {
        uint256 available = liquidity[msg.sender];
        if (available < amount) {
            revert InsufficientLiquidity(available, amount);
        }

        uint256 ethReserve = address(this).balance;
        uint256 tokenReserve = token.balanceOf(address(this));
        ethAmount = (amount * ethReserve) / totalLiquidity;
        tokenAmount = (amount * tokenReserve) / totalLiquidity;

        if (ethAmount < minEthOutput) {
            revert InsufficientOutputAmount(ethAmount, minEthOutput);
        }
        if (tokenAmount < minTokenOutput) {
            revert InsufficientOutputAmount(tokenAmount, minTokenOutput);
        }

        liquidity[msg.sender] -= amount;
        totalLiquidity -= amount;

        (bool sent, ) = payable(msg.sender).call{ value: ethAmount }("");
        if (!sent) revert EthTransferFailed();

        if (!token.transfer(msg.sender, tokenAmount)) {
            revert TokenTransferFailed();
        }

        emit LiquidityRemoved(msg.sender, amount, ethAmount, tokenAmount);
        return (ethAmount, tokenAmount);
    }

    receive() external payable {
        revert EthTransferFailed();
    }
}
