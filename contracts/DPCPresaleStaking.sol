// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title DPCPresaleStaking
/// @notice Presale accounting contract for Digital Public Coin (DPC), the native coin of DPC Chain.
/// @dev DPC is not minted here as an ERC-20. Buyers receive a native DPC claim after claims are enabled.
///
/// Solvency model:
/// - Every staking position earns its stage's monthly compounding reward for at most
///   `STAKING_TERM_MONTHS` months. After that the position stops growing.
/// - The maximum reward of a position is reserved from a pre-funded native DPC reward pool
///   at purchase time. `buyAndStake` reverts when the pool cannot cover the new position,
///   so the contract can never promise more staking rewards than it holds.
/// - Native DPC that covers purchased principal is funded separately (e.g. from the presale
///   allocation) with `fundPrincipal`. The owner can only withdraw native DPC that exceeds all
///   outstanding principal and reward obligations.
contract DPCPresaleStaking is Ownable, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;
    uint256 public constant TOTAL_SUPPLY_DPC = 5_000_000_000 ether;
    uint256 public constant PRESALE_SUPPLY_DPC = 1_000_000_000 ether;
    uint256 public constant STAGE_COUNT = 50;
    uint256 public constant STAGE_SIZE_DPC = 20_000_000 ether;
    uint256 public constant START_PRICE_USDC = 8_000; // 0.008 USDC with 6 decimals
    uint256 public constant PRICE_STEP_USDC = 500; // 0.0005 USDC with 6 decimals
    uint256 public constant START_APY_BPS = 120_000; // 1200%
    uint256 public constant FINAL_APY_BPS = 5_000; // 50%
    uint256 public constant START_MONTHLY_REWARD_BPS = 2_380; // approx. effective monthly rate for 1200% APY
    uint256 public constant FINAL_MONTHLY_REWARD_BPS = 344; // approx. effective monthly rate for 50% APY
    uint256 public constant MONTH = 30 days;
    uint256 public constant STAKING_TERM_MONTHS = 12;
    uint256 public constant MAX_POSITIONS_PER_ACCOUNT = 100;
    uint256 public constant MAX_REFERRAL_REWARD_BPS = 2_500;

    IERC20 public immutable usdc;
    address public treasury;
    bool public claimsEnabled;
    uint256 public referralRewardBps = 2_500;
    uint256 public soldDpc;

    /// @notice Native DPC deposited for staking rewards.
    uint256 public rewardPoolDpc;
    /// @notice Maximum staking rewards already promised to open positions.
    uint256 public reservedRewardDpc;
    /// @notice Native DPC paid out by `claimDpc` (principal and rewards).
    uint256 public totalClaimedDpc;

    mapping(uint256 => uint256) public stageSoldDpc;
    mapping(address => uint256) public purchasedDpc;
    mapping(address => uint256) public claimedDpc;
    mapping(address => uint256) public affiliateRewardsUsdc;

    struct StakingPosition {
        uint256 principalDpc;
        uint256 createdAt;
        uint256 stage;
        uint256 apyBps;
        uint256 monthlyRewardBps;
    }

    mapping(address => StakingPosition[]) private stakingPositions;

    event TreasuryUpdated(address indexed treasury);
    event ReferralRewardBpsUpdated(uint256 rewardBps);
    event PresalePurchase(
        address indexed buyer,
        uint256 usdcAmount,
        uint256 dpcAmount,
        bool staked,
        address indexed referrer,
        uint256 referralRewardUsdc
    );
    event StakingRewardReserved(address indexed account, uint256 indexed positionIndex, uint256 maxRewardDpc);
    event ClaimsEnabled(bool enabled);
    event DpcClaimed(address indexed account, uint256 amount);
    event RewardPoolFunded(address indexed from, uint256 amount);
    event PrincipalFunded(address indexed from, uint256 amount);
    event ExcessNativeWithdrawn(address indexed to, uint256 amount);
    event RescueERC20(address indexed token, address indexed to, uint256 amount);

    error InvalidAmount();
    error InvalidAddress();
    error PresaleSoldOut();
    error SelfReferral();
    error ClaimsClosed();
    error NothingToClaim();
    error NativeTransferFailed();
    error InsufficientRewardPool(uint256 required, uint256 available);
    error InsufficientNativeBalance(uint256 required, uint256 available);
    error TooManyPositions();
    error UnsupportedUsdcDecimals();
    error DirectTransferNotAllowed();

    constructor(address usdcToken, address treasuryWallet, address initialOwner) Ownable(initialOwner) {
        if (usdcToken == address(0) || treasuryWallet == address(0) || initialOwner == address(0)) {
            revert InvalidAddress();
        }
        if (IERC20Metadata(usdcToken).decimals() != 6) revert UnsupportedUsdcDecimals();

        usdc = IERC20(usdcToken);
        treasury = treasuryWallet;
    }

    /// @dev Plain transfers are rejected so every deposit is booked as principal or reward funding.
    receive() external payable {
        revert DirectTransferNotAllowed();
    }

    // ---------------------------------------------------------------------
    // Funding
    // ---------------------------------------------------------------------

    /// @notice Deposits native DPC that backs staking rewards. Anyone may fund; only the owner can withdraw excess.
    function fundRewardPool() external payable {
        if (msg.value == 0) revert InvalidAmount();
        rewardPoolDpc += msg.value;
        emit RewardPoolFunded(msg.sender, msg.value);
    }

    /// @notice Deposits native DPC that backs purchased presale principal.
    function fundPrincipal() external payable {
        if (msg.value == 0) revert InvalidAmount();
        emit PrincipalFunded(msg.sender, msg.value);
    }

    /// @notice Native DPC still owed to buyers (unclaimed principal plus reserved rewards).
    function outstandingObligationsDpc() public view returns (uint256) {
        return soldDpc + reservedRewardDpc - totalClaimedDpc;
    }

    /// @notice Reward pool capacity that is not yet promised to a staking position.
    function availableRewardPoolDpc() public view returns (uint256) {
        return rewardPoolDpc - reservedRewardDpc;
    }

    /// @notice Native DPC above all obligations and above the unreserved reward pool.
    function excessNativeDpc() public view returns (uint256) {
        uint256 locked = outstandingObligationsDpc() + availableRewardPoolDpc();
        uint256 balance = address(this).balance;
        return balance > locked ? balance - locked : 0;
    }

    /// @notice Withdraws only native DPC that is not needed for principal or rewards.
    function withdrawExcessNative(address payable to, uint256 amount) external onlyOwner nonReentrant {
        if (to == address(0)) revert InvalidAddress();
        uint256 excess = excessNativeDpc();
        if (amount == 0 || amount > excess) revert InsufficientNativeBalance(amount, excess);
        (bool success, ) = to.call{value: amount}("");
        if (!success) revert NativeTransferFailed();
        emit ExcessNativeWithdrawn(to, amount);
    }

    /// @notice Returns unreserved reward-pool DPC to `to`, e.g. after the presale ends.
    function withdrawUnreservedRewardPool(address payable to, uint256 amount) external onlyOwner nonReentrant {
        if (to == address(0)) revert InvalidAddress();
        uint256 available = availableRewardPoolDpc();
        if (amount == 0 || amount > available) revert InsufficientRewardPool(amount, available);
        rewardPoolDpc -= amount;
        (bool success, ) = to.call{value: amount}("");
        if (!success) revert NativeTransferFailed();
        emit ExcessNativeWithdrawn(to, amount);
    }

    // ---------------------------------------------------------------------
    // Presale
    // ---------------------------------------------------------------------

    function buy(uint256 usdcAmount, address referrer) external nonReentrant whenNotPaused {
        _purchase(usdcAmount, referrer, false);
    }

    function buyAndStake(uint256 usdcAmount, address referrer) external nonReentrant whenNotPaused {
        _purchase(usdcAmount, referrer, true);
    }

    function _purchase(uint256 usdcAmount, address referrer, bool stakePurchase) internal {
        if (usdcAmount == 0) revert InvalidAmount();
        if (referrer == msg.sender) revert SelfReferral();

        (uint256 dpcAmount, uint256 purchaseStage, uint256 usdcUsed) = quote(usdcAmount);
        if (dpcAmount == 0 || usdcUsed == 0 || soldDpc + dpcAmount > PRESALE_SUPPLY_DPC) revert PresaleSoldOut();

        uint256 referralReward = 0;
        uint256 treasuryAmount = usdcUsed;

        if (referrer != address(0) && referralRewardBps > 0) {
            referralReward = (usdcUsed * referralRewardBps) / BPS;
            treasuryAmount = usdcUsed - referralReward;
            affiliateRewardsUsdc[referrer] += referralReward;
        }

        _recordStageSale(dpcAmount);
        purchasedDpc[msg.sender] += dpcAmount;

        if (stakePurchase) {
            StakingPosition[] storage positions = stakingPositions[msg.sender];
            if (positions.length >= MAX_POSITIONS_PER_ACCOUNT) revert TooManyPositions();

            uint256 monthlyBps = stageMonthlyRewardBps(purchaseStage);
            uint256 maxReward = maxStakingRewardDpc(dpcAmount, monthlyBps);
            uint256 available = availableRewardPoolDpc();
            if (maxReward > available) revert InsufficientRewardPool(maxReward, available);
            reservedRewardDpc += maxReward;

            positions.push(
                StakingPosition({
                    principalDpc: dpcAmount,
                    createdAt: block.timestamp,
                    stage: purchaseStage,
                    apyBps: stageApyBps(purchaseStage),
                    monthlyRewardBps: monthlyBps
                })
            );
            emit StakingRewardReserved(msg.sender, positions.length - 1, maxReward);
        }

        // Effects are booked before the external token transfers (checks-effects-interactions).
        usdc.safeTransferFrom(msg.sender, treasury, treasuryAmount);

        if (referralReward > 0) {
            usdc.safeTransferFrom(msg.sender, referrer, referralReward);
        }

        emit PresalePurchase(msg.sender, usdcUsed, dpcAmount, stakePurchase, referrer, referralReward);
    }

    /// @notice Backwards-compatible quote used by existing clients.
    function quoteDpcForUsdc(uint256 usdcAmount) public view returns (uint256 dpcAmount, uint256 lastStage) {
        (dpcAmount, lastStage, ) = quote(usdcAmount);
    }

    /// @notice Quotes DPC for `usdcAmount` and how much USDC is actually charged.
    /// @dev If the remaining presale supply is smaller than the request, only `usdcUsed` is charged.
    function quote(uint256 usdcAmount) public view returns (uint256 dpcAmount, uint256 lastStage, uint256 usdcUsed) {
        uint256 remainingUsdc = usdcAmount;
        uint256 simulatedSold = soldDpc;

        while (remainingUsdc > 0 && simulatedSold < PRESALE_SUPPLY_DPC) {
            uint256 stage = _stageForSold(simulatedSold);
            uint256 stageSold = simulatedSold - ((stage - 1) * STAGE_SIZE_DPC);
            uint256 availableDpc = STAGE_SIZE_DPC - stageSold;
            uint256 price = stagePriceUsdc(stage);
            uint256 costToFillStage = (availableDpc * price) / 1 ether;

            lastStage = stage;

            if (remainingUsdc >= costToFillStage) {
                dpcAmount += availableDpc;
                simulatedSold += availableDpc;
                remainingUsdc -= costToFillStage;
            } else {
                uint256 partialDpc = (remainingUsdc * 1 ether) / price;
                dpcAmount += partialDpc;
                simulatedSold += partialDpc;
                remainingUsdc = 0;
            }
        }

        usdcUsed = usdcAmount - remainingUsdc;
    }

    // ---------------------------------------------------------------------
    // Claims and staking
    // ---------------------------------------------------------------------

    function claimableDpc(address account) public view returns (uint256) {
        uint256 gross = purchasedDpc[account] + stakingRewardDpc(account);

        if (gross <= claimedDpc[account]) {
            return 0;
        }

        return gross - claimedDpc[account];
    }

    function claimDpc() external nonReentrant {
        if (!claimsEnabled) revert ClaimsClosed();

        uint256 amount = claimableDpc(msg.sender);
        if (amount == 0) revert NothingToClaim();
        if (address(this).balance < amount) revert InsufficientNativeBalance(amount, address(this).balance);

        claimedDpc[msg.sender] += amount;
        totalClaimedDpc += amount;

        (bool success, ) = payable(msg.sender).call{value: amount}("");
        if (!success) revert NativeTransferFailed();

        emit DpcClaimed(msg.sender, amount);
    }

    /// @notice Accrued staking rewards, capped at `STAKING_TERM_MONTHS` full months per position.
    function stakingRewardDpc(address account) public view returns (uint256 rewardDpc) {
        StakingPosition[] storage positions = stakingPositions[account];

        for (uint256 i = 0; i < positions.length; i++) {
            StakingPosition storage position = positions[i];
            uint256 monthsElapsed = (block.timestamp - position.createdAt) / MONTH;
            if (monthsElapsed > STAKING_TERM_MONTHS) monthsElapsed = STAKING_TERM_MONTHS;
            rewardDpc += _compoundedReward(position.principalDpc, position.monthlyRewardBps, monthsElapsed);
        }
    }

    /// @notice Maximum reward a position can earn over the full staking term.
    function maxStakingRewardDpc(uint256 principalDpc, uint256 monthlyRewardBps) public pure returns (uint256) {
        return _compoundedReward(principalDpc, monthlyRewardBps, STAKING_TERM_MONTHS);
    }

    function _compoundedReward(uint256 principal, uint256 monthlyBps, uint256 months) internal pure returns (uint256) {
        uint256 balance = principal;
        for (uint256 monthIndex = 0; monthIndex < months; monthIndex++) {
            balance += (balance * monthlyBps) / BPS;
        }
        return balance - principal;
    }

    function stakingPositionCount(address account) external view returns (uint256) {
        return stakingPositions[account].length;
    }

    function stakingPosition(address account, uint256 index) external view returns (StakingPosition memory) {
        return stakingPositions[account][index];
    }

    /// @notice Timestamp after which a position no longer accrues rewards.
    function stakingPositionEndsAt(address account, uint256 index) external view returns (uint256) {
        return stakingPositions[account][index].createdAt + (STAKING_TERM_MONTHS * MONTH);
    }

    // ---------------------------------------------------------------------
    // Stage math
    // ---------------------------------------------------------------------

    function stagePriceUsdc(uint256 stage) public pure returns (uint256) {
        require(stage >= 1 && stage <= STAGE_COUNT, "DPC: invalid stage");
        return START_PRICE_USDC + ((stage - 1) * PRICE_STEP_USDC);
    }

    function stageApyBps(uint256 stage) public pure returns (uint256) {
        require(stage >= 1 && stage <= STAGE_COUNT, "DPC: invalid stage");
        uint256 decrease = ((START_APY_BPS - FINAL_APY_BPS) * (stage - 1)) / (STAGE_COUNT - 1);
        return START_APY_BPS - decrease;
    }

    function stageMonthlyRewardBps(uint256 stage) public pure returns (uint256) {
        require(stage >= 1 && stage <= STAGE_COUNT, "DPC: invalid stage");
        uint256 decrease =
            ((START_MONTHLY_REWARD_BPS - FINAL_MONTHLY_REWARD_BPS) * (stage - 1)) / (STAGE_COUNT - 1);
        return START_MONTHLY_REWARD_BPS - decrease;
    }

    function currentStage() public view returns (uint256) {
        if (soldDpc >= PRESALE_SUPPLY_DPC) {
            return STAGE_COUNT;
        }

        return _stageForSold(soldDpc);
    }

    function _stageForSold(uint256 sold) internal pure returns (uint256) {
        return (sold / STAGE_SIZE_DPC) + 1;
    }

    function _recordStageSale(uint256 dpcAmount) internal {
        uint256 remainingDpc = dpcAmount;

        while (remainingDpc > 0) {
            uint256 stage = _stageForSold(soldDpc);
            uint256 stageSold = soldDpc - ((stage - 1) * STAGE_SIZE_DPC);
            uint256 availableDpc = STAGE_SIZE_DPC - stageSold;
            uint256 fillAmount = remainingDpc > availableDpc ? availableDpc : remainingDpc;

            stageSoldDpc[stage] += fillAmount;
            soldDpc += fillAmount;
            remainingDpc -= fillAmount;
        }
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setTreasury(address treasuryWallet) external onlyOwner {
        if (treasuryWallet == address(0)) revert InvalidAddress();
        treasury = treasuryWallet;
        emit TreasuryUpdated(treasuryWallet);
    }

    function setReferralRewardBps(uint256 rewardBps) external onlyOwner {
        require(rewardBps <= MAX_REFERRAL_REWARD_BPS, "DPC: referral too high");
        referralRewardBps = rewardBps;
        emit ReferralRewardBpsUpdated(rewardBps);
    }

    function setClaimsEnabled(bool enabled) external onlyOwner {
        claimsEnabled = enabled;
        emit ClaimsEnabled(enabled);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function rescueERC20(address token, address to, uint256 amount) external onlyOwner {
        if (token == address(0) || to == address(0)) revert InvalidAddress();
        IERC20(token).safeTransfer(to, amount);
        emit RescueERC20(token, to, amount);
    }
}
