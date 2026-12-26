// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/EIP712.sol";

/// @notice DPC-chain representation of USDC escrowed in the BaseUSDCVault.
/// @dev Deliberately labeled USDC.e: it is backed by escrow, not Circle-issued on DPC.
contract DPCWrappedUSDC is ERC20, Ownable, Pausable, EIP712 {
    bytes32 private constant DEPOSIT_TYPEHASH = keccak256(
        "Deposit(uint256 depositId,uint256 amount,address recipient,uint256 baseChainId,address baseVault,address token)"
    );
    uint256 public immutable baseChainId;
    address public immutable baseVault;
    uint256 public threshold;
    uint256 public nextWithdrawalId;
    mapping(address => bool) public isSigner;
    address[] public signers;
    mapping(uint256 => bool) public depositClaimed;

    event DepositClaimed(uint256 indexed depositId, address indexed recipient, uint256 amount);
    event WithdrawalRequested(uint256 indexed withdrawalId, address indexed dpcOwner, address indexed baseRecipient, uint256 amount);
    event SignersUpdated(uint256 threshold, address[] signers);

    constructor(
        uint256 baseChainId_,
        address baseVault_,
        address owner_,
        address[] memory signers_,
        uint256 threshold_
    ) ERC20("DPC Bridged USDC", "USDC.e") Ownable(owner_) EIP712("DPC Wrapped USDC", "1") {
        require(baseChainId_ != 0 && baseVault_ != address(0), "Bridge: INVALID_BASE_CONFIG");
        baseChainId = baseChainId_;
        baseVault = baseVault_;
        _setSigners(signers_, threshold_);
    }

    function decimals() public pure override returns (uint8) { return 6; }

    /// @notice Mints the DPC representation after a quorum attests a finalized Base escrow deposit.
    function claimFromBase(uint256 depositId, uint256 amount, address recipient, bytes[] calldata signatures) external whenNotPaused {
        require(amount != 0 && recipient != address(0), "Bridge: INVALID_DEPOSIT");
        require(!depositClaimed[depositId], "Bridge: DEPOSIT_ALREADY_CLAIMED");
        bytes32 structHash = keccak256(abi.encode(
            DEPOSIT_TYPEHASH, depositId, amount, recipient, baseChainId, baseVault, address(this)
        ));
        _verify(_hashTypedDataV4(structHash), signatures);
        depositClaimed[depositId] = true;
        _mint(recipient, amount);
        emit DepositClaimed(depositId, recipient, amount);
    }

    /// @notice Burns wrapped USDC and records a Base release request for the bridge operators.
    function requestWithdrawal(uint256 amount, address baseRecipient) external whenNotPaused returns (uint256 withdrawalId) {
        require(amount != 0 && baseRecipient != address(0), "Bridge: INVALID_WITHDRAWAL");
        _burn(msg.sender, amount);
        withdrawalId = nextWithdrawalId++;
        emit WithdrawalRequested(withdrawalId, msg.sender, baseRecipient, amount);
    }

    function setSigners(address[] calldata signers_, uint256 threshold_) external onlyOwner {
        _setSigners(signers_, threshold_);
    }

    function pause() external onlyOwner { _pause(); }
    function unpause() external onlyOwner { _unpause(); }
    function signerCount() external view returns (uint256) { return signers.length; }

    function _setSigners(address[] memory signers_, uint256 threshold_) internal {
        require(signers_.length > 0 && threshold_ > 0 && threshold_ <= signers_.length, "Bridge: INVALID_QUORUM");
        for (uint256 i; i < signers.length; ++i) isSigner[signers[i]] = false;
        delete signers;
        for (uint256 i; i < signers_.length; ++i) {
            address signer = signers_[i];
            require(signer != address(0) && !isSigner[signer], "Bridge: INVALID_SIGNER");
            isSigner[signer] = true;
            signers.push(signer);
        }
        threshold = threshold_;
        emit SignersUpdated(threshold_, signers_);
    }

    function _verify(bytes32 digest, bytes[] calldata signatures) internal view {
        require(signatures.length >= threshold, "Bridge: QUORUM_NOT_MET");
        address previous;
        for (uint256 i; i < signatures.length; ++i) {
            address recovered = ECDSA.recover(digest, signatures[i]);
            require(recovered > previous, "Bridge: SIGNERS_NOT_SORTED");
            require(isSigner[recovered], "Bridge: UNAUTHORIZED_SIGNER");
            previous = recovered;
        }
    }
}
