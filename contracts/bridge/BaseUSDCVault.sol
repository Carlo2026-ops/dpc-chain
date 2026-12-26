// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice Holds native Circle USDC on Base for the permissioned DPC bridge.
/// @dev Withdrawals require a sorted threshold of independent bridge signatures.
contract BaseUSDCVault is Ownable, Pausable, ReentrancyGuard, EIP712 {
    using SafeERC20 for IERC20;

    bytes32 private constant WITHDRAWAL_TYPEHASH = keccak256(
        "Withdrawal(uint256 withdrawalId,uint256 amount,address recipient,uint256 dpcChainId,address dpcBridge,address vault)"
    );
    bytes32 private constant MINT_ACK_TYPEHASH = keccak256(
        "MintAck(uint256 depositId,uint256 baseChainId,uint256 dpcChainId,address dpcBridge,address vault)"
    );

    IERC20 public immutable usdc;
    uint256 public immutable dpcChainId;
    address public dpcBridge;
    uint256 public threshold;
    uint256 public nextDepositId;
    mapping(address => bool) public isSigner;
    address[] public signers;
    mapping(uint256 => bool) public depositMintConfirmed;
    mapping(uint256 => bool) public withdrawalReleased;

    event DepositInitiated(uint256 indexed depositId, address indexed sender, address indexed dpcRecipient, uint256 amount);
    event DepositMintConfirmed(uint256 indexed depositId);
    event WithdrawalReleased(uint256 indexed withdrawalId, address indexed recipient, uint256 amount);
    event SignersUpdated(uint256 threshold, address[] signers);

    constructor(
        IERC20 usdc_,
        uint256 dpcChainId_,
        address owner_,
        address[] memory signers_,
        uint256 threshold_
    ) Ownable(owner_) EIP712("DPC Base USDC Vault", "1") {
        require(address(usdc_) != address(0), "Vault: ZERO_ADDRESS");
        require(dpcChainId_ != 0, "Vault: ZERO_CHAIN_ID");
        usdc = usdc_;
        dpcChainId = dpcChainId_;
        _setSigners(signers_, threshold_);
    }

    /// @notice Sets the DPC-side bridge once, after both chain deployments are known.
    function setDpcBridge(address bridge_) external onlyOwner {
        require(dpcBridge == address(0) && bridge_ != address(0), "Vault: BRIDGE_ALREADY_SET");
        dpcBridge = bridge_;
    }

    function deposit(uint256 amount, address dpcRecipient) external nonReentrant whenNotPaused returns (uint256 depositId) {
        require(amount != 0 && dpcRecipient != address(0), "Vault: INVALID_DEPOSIT");
        uint256 beforeBalance = usdc.balanceOf(address(this));
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        require(usdc.balanceOf(address(this)) - beforeBalance == amount, "Vault: FEE_TOKEN_UNSUPPORTED");
        depositId = nextDepositId++;
        emit DepositInitiated(depositId, msg.sender, dpcRecipient, amount);
    }

    /// @notice Quorum acknowledgment after the matching DPC wrapped-USDC mint is final.
    function confirmDepositMinted(uint256 depositId, bytes[] calldata signatures) external whenNotPaused {
        require(dpcBridge != address(0), "Vault: BRIDGE_NOT_SET");
        require(depositId < nextDepositId && !depositMintConfirmed[depositId], "Vault: INVALID_DEPOSIT_ID");
        bytes32 structHash = keccak256(abi.encode(MINT_ACK_TYPEHASH, depositId, block.chainid, dpcChainId, dpcBridge, address(this)));
        _verify(_hashTypedDataV4(structHash), signatures);
        depositMintConfirmed[depositId] = true;
        emit DepositMintConfirmed(depositId);
    }

    /// @notice Releases locked USDC only after a finalized burn request on DPC Chain.
    function releaseWithdrawal(
        uint256 withdrawalId,
        uint256 amount,
        address recipient,
        bytes[] calldata signatures
    ) external nonReentrant whenNotPaused {
        require(dpcBridge != address(0), "Vault: BRIDGE_NOT_SET");
        require(amount != 0 && recipient != address(0), "Vault: INVALID_WITHDRAWAL");
        require(!withdrawalReleased[withdrawalId], "Vault: ALREADY_RELEASED");
        bytes32 structHash = keccak256(abi.encode(
            WITHDRAWAL_TYPEHASH, withdrawalId, amount, recipient, dpcChainId, dpcBridge, address(this)
        ));
        _verify(_hashTypedDataV4(structHash), signatures);
        withdrawalReleased[withdrawalId] = true;
        usdc.safeTransfer(recipient, amount);
        emit WithdrawalReleased(withdrawalId, recipient, amount);
    }

    function setSigners(address[] calldata signers_, uint256 threshold_) external onlyOwner {
        _setSigners(signers_, threshold_);
    }

    function pause() external onlyOwner { _pause(); }
    function unpause() external onlyOwner { _unpause(); }

    function signerCount() external view returns (uint256) { return signers.length; }

    function _setSigners(address[] memory signers_, uint256 threshold_) internal {
        require(signers_.length > 0 && threshold_ > 0 && threshold_ <= signers_.length, "Vault: INVALID_QUORUM");
        for (uint256 i; i < signers.length; ++i) isSigner[signers[i]] = false;
        delete signers;
        for (uint256 i; i < signers_.length; ++i) {
            address signer = signers_[i];
            require(signer != address(0) && !isSigner[signer], "Vault: INVALID_SIGNER");
            isSigner[signer] = true;
            signers.push(signer);
        }
        threshold = threshold_;
        emit SignersUpdated(threshold_, signers_);
    }

    function _verify(bytes32 digest, bytes[] calldata signatures) internal view {
        require(signatures.length >= threshold, "Vault: QUORUM_NOT_MET");
        address previous;
        for (uint256 i; i < signatures.length; ++i) {
            address recovered = ECDSA.recover(digest, signatures[i]);
            require(recovered > previous, "Vault: SIGNERS_NOT_SORTED");
            require(isSigner[recovered], "Vault: UNAUTHORIZED_SIGNER");
            previous = recovered;
        }
    }
}
