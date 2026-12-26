// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

/// @title DPCPresaleDistributor
/// @notice Pays out native DPC to presale buyers (who paid in USDC on Solana) on DPC Chain.
///
/// The presale ledger is published as a Merkle tree of (account, cumulativeAmount) entries, where
/// `cumulativeAmount` is everything the account is entitled to so far (purchases plus any staking
/// rewards). Because amounts are cumulative, the tree can be republished while the presale keeps
/// running; each account can only ever receive `cumulativeAmount - claimed[account]`.
///
/// Safety properties:
///   - The admin (treasury safe) can only PROPOSE a new root. It becomes active after `rootDelay`
///     (48 h at launch), so buyers and the community can verify every update before it counts.
///     A pending root can be cancelled during the delay.
///   - Payouts always go to the account in the leaf; anyone may submit a claim (or a batch of claims)
///     on someone else's behalf, so buyers without DPC for gas can be paid by a relayer.
///   - The admin cannot withdraw the presale DPC. Only after `sweepAfter` (launch + 3 years) can
///     unclaimed DPC be sent to the immutable `sweepRecipient`.
///   - No upgradeability. Storage starts empty, so the runtime code can be placed into genesis.
contract DPCPresaleDistributor {
    address public immutable admin;
    address public immutable sweepRecipient;
    uint256 public immutable sweepAfter;
    uint256 public immutable rootDelay;

    bytes32 public merkleRoot;                    // slot 0
    bytes32 public pendingRoot;                   // slot 1
    uint256 public pendingRootActivation;         // slot 2
    uint256 public rootVersion;                   // slot 3
    uint256 public totalClaimed;                  // slot 4
    mapping(address => uint256) public claimed;   // slot 5
    bool private _locked;                         // slot 6

    event RootProposed(bytes32 indexed root, uint256 activatesAt, string ledgerUri);
    event RootCancelled(bytes32 indexed root);
    event RootActivated(bytes32 indexed root, uint256 version);
    event Claimed(address indexed account, uint256 amount, uint256 cumulativeClaimed);
    event Swept(address indexed to, uint256 amount);

    error InvalidConfig();
    error OnlyAdmin();
    error NoPendingRoot();
    error TooEarly(uint256 activatesAt);
    error InvalidProof();
    error NothingToClaim();
    error TransferFailed();
    error Reentrancy();
    error LengthMismatch();
    error DepositsNotAccepted();

    modifier onlyAdmin() {
        if (msg.sender != admin) revert OnlyAdmin();
        _;
    }

    modifier nonReentrant() {
        if (_locked) revert Reentrancy();
        _locked = true;
        _;
        _locked = false;
    }

    constructor(address admin_, address sweepRecipient_, uint256 sweepAfter_, uint256 rootDelay_) payable {
        if (admin_ == address(0) || sweepRecipient_ == address(0) || rootDelay_ < 1 hours) revert InvalidConfig();
        admin = admin_;
        sweepRecipient = sweepRecipient_;
        sweepAfter = sweepAfter_;
        rootDelay = rootDelay_;
    }

    /// @dev Top-ups (e.g. for staking rewards) must come from the admin so nothing gets stuck by mistake.
    receive() external payable {
        if (msg.sender != admin) revert DepositsNotAccepted();
    }

    // ------------------------------------------------------------------
    // Root management (timelocked)
    // ------------------------------------------------------------------

    function proposeRoot(bytes32 root, string calldata ledgerUri) external onlyAdmin {
        if (root == bytes32(0)) revert InvalidConfig();
        pendingRoot = root;
        pendingRootActivation = block.timestamp + rootDelay;
        emit RootProposed(root, pendingRootActivation, ledgerUri);
    }

    function cancelPendingRoot() external onlyAdmin {
        bytes32 root = pendingRoot;
        if (root == bytes32(0)) revert NoPendingRoot();
        pendingRoot = bytes32(0);
        pendingRootActivation = 0;
        emit RootCancelled(root);
    }

    /// @notice Activates the pending root once its delay has passed. Callable by anyone.
    function activateRoot() external {
        bytes32 root = pendingRoot;
        if (root == bytes32(0)) revert NoPendingRoot();
        if (block.timestamp < pendingRootActivation) revert TooEarly(pendingRootActivation);
        merkleRoot = root;
        pendingRoot = bytes32(0);
        pendingRootActivation = 0;
        rootVersion += 1;
        emit RootActivated(root, rootVersion);
    }

    // ------------------------------------------------------------------
    // Claims
    // ------------------------------------------------------------------

    /// @notice Leaf format (OpenZeppelin standard Merkle tree, double hashed):
    ///         keccak256(bytes.concat(keccak256(abi.encode(account, cumulativeAmount))))
    function leaf(address account, uint256 cumulativeAmount) public pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(account, cumulativeAmount))));
    }

    function claimable(address account, uint256 cumulativeAmount, bytes32[] calldata proof) external view returns (uint256) {
        if (!MerkleProof.verifyCalldata(proof, merkleRoot, leaf(account, cumulativeAmount))) return 0;
        uint256 done = claimed[account];
        return cumulativeAmount > done ? cumulativeAmount - done : 0;
    }

    /// @notice Pays `account` everything it is entitled to under the active root.
    function claim(address account, uint256 cumulativeAmount, bytes32[] calldata proof) external nonReentrant returns (uint256) {
        uint256 amount = _claim(account, cumulativeAmount, proof);
        if (amount == 0) revert NothingToClaim();
        return amount;
    }

    /// @notice Relayer helper: claims for many accounts; entries with nothing to claim are skipped.
    function claimMany(
        address[] calldata accounts,
        uint256[] calldata cumulativeAmounts,
        bytes32[][] calldata proofs
    ) external nonReentrant returns (uint256 total) {
        if (accounts.length != cumulativeAmounts.length || accounts.length != proofs.length) revert LengthMismatch();
        for (uint256 i; i < accounts.length; ++i) {
            total += _claim(accounts[i], cumulativeAmounts[i], proofs[i]);
        }
    }

    function _claim(address account, uint256 cumulativeAmount, bytes32[] calldata proof) internal returns (uint256 amount) {
        if (!MerkleProof.verifyCalldata(proof, merkleRoot, leaf(account, cumulativeAmount))) revert InvalidProof();
        uint256 done = claimed[account];
        if (cumulativeAmount <= done) return 0;
        amount = cumulativeAmount - done;
        claimed[account] = cumulativeAmount;
        totalClaimed += amount;
        // Plain value transfer with limited gas semantics is avoided on purpose: smart-wallet buyers
        // must be able to receive. Reentrancy is blocked by the guard and state is updated first.
        (bool success, ) = payable(account).call{value: amount}("");
        if (!success) revert TransferFailed();
        emit Claimed(account, amount, cumulativeAmount);
    }

    // ------------------------------------------------------------------
    // End of life
    // ------------------------------------------------------------------

    /// @notice After `sweepAfter`, sends unclaimed DPC to the immutable sweep recipient.
    function sweep() external onlyAdmin nonReentrant {
        if (block.timestamp < sweepAfter) revert TooEarly(sweepAfter);
        uint256 amount = address(this).balance;
        (bool success, ) = payable(sweepRecipient).call{value: amount}("");
        if (!success) revert TransferFailed();
        emit Swept(sweepRecipient, amount);
    }
}
