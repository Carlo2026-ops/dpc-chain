// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @title DPCMultisig
/// @notice M-of-N owner wallet for DPC Chain. Holds the yearly supply-lock releases and owns
///         the protocol contracts (factory fee manager, presale, bridge).
/// @dev Owners approve a transaction off-chain by signing EIP-712 typed data:
///      Transaction(address to,uint256 value,bytes data,uint256 nonce,uint256 deadline)
///      Anyone may submit the signatures. Signatures must be sorted by signer address (ascending).
///
///      Storage layout is fixed and documented because the launch genesis pre-populates it:
///        slot 0: address[] _owners   (length; elements at keccak256(0) + i)
///        slot 1: mapping(address => bool) isOwner   (keccak256(abi.encode(owner, 1)))
///        slot 2: uint256 threshold
///        slot 3: uint256 nonce
///      The contract has no immutables and no inheritance with storage, so its runtime code
///      can be placed at any address in a genesis file.
contract DPCMultisig {
    address[] private _owners;
    mapping(address => bool) public isOwner;
    uint256 public threshold;
    uint256 public nonce;

    uint256 public constant MAX_OWNERS = 20;

    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant NAME_HASH = keccak256("DPC Multisig");
    bytes32 private constant VERSION_HASH = keccak256("1");
    bytes32 public constant TRANSACTION_TYPEHASH =
        keccak256("Transaction(address to,uint256 value,bytes data,uint256 nonce,uint256 deadline)");

    event Deposit(address indexed from, uint256 amount);
    event Executed(uint256 indexed nonce, address indexed to, uint256 value, bytes data);
    event OwnerAdded(address indexed owner);
    event OwnerRemoved(address indexed owner);
    event ThresholdChanged(uint256 threshold);

    error OnlySelf();
    error InvalidOwner(address owner);
    error InvalidThreshold();
    error Expired();
    error NotEnoughSignatures();
    error SignersNotSorted();
    error NotAnOwner(address signer);
    error CallFailed(bytes returnData);

    modifier onlySelf() {
        if (msg.sender != address(this)) revert OnlySelf();
        _;
    }

    constructor(address[] memory owners_, uint256 threshold_) {
        if (owners_.length == 0 || owners_.length > MAX_OWNERS) revert InvalidThreshold();
        for (uint256 i; i < owners_.length; ++i) _addOwner(owners_[i]);
        _setThreshold(threshold_);
    }

    receive() external payable {
        emit Deposit(msg.sender, msg.value);
    }

    // ------------------------------------------------------------------
    // Execution
    // ------------------------------------------------------------------

    /// @notice Executes a call approved by at least `threshold` owners.
    function execute(
        address to,
        uint256 value,
        bytes calldata data,
        uint256 deadline,
        bytes[] calldata signatures
    ) external returns (bytes memory result) {
        if (block.timestamp > deadline) revert Expired();
        uint256 currentNonce = nonce;
        bytes32 digest = getTransactionHash(to, value, data, currentNonce, deadline);
        _verify(digest, signatures);
        nonce = currentNonce + 1;

        bool success;
        (success, result) = to.call{value: value}(data);
        if (!success) revert CallFailed(result);
        emit Executed(currentNonce, to, value, data);
    }

    function domainSeparator() public view returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, address(this)));
    }

    function getTransactionHash(
        address to,
        uint256 value,
        bytes calldata data,
        uint256 txNonce,
        uint256 deadline
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(TRANSACTION_TYPEHASH, to, value, keccak256(data), txNonce, deadline));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

    function _verify(bytes32 digest, bytes[] calldata signatures) internal view {
        if (signatures.length < threshold) revert NotEnoughSignatures();
        address previous;
        for (uint256 i; i < signatures.length; ++i) {
            address signer = ECDSA.recover(digest, signatures[i]);
            if (signer <= previous) revert SignersNotSorted();
            if (!isOwner[signer]) revert NotAnOwner(signer);
            previous = signer;
        }
    }

    // ------------------------------------------------------------------
    // Owner management (only through execute)
    // ------------------------------------------------------------------

    function getOwners() external view returns (address[] memory) {
        return _owners;
    }

    function ownerCount() external view returns (uint256) {
        return _owners.length;
    }

    function addOwner(address owner, uint256 newThreshold) external onlySelf {
        if (_owners.length >= MAX_OWNERS) revert InvalidOwner(owner);
        _addOwner(owner);
        _setThreshold(newThreshold);
    }

    function removeOwner(address owner, uint256 newThreshold) external onlySelf {
        if (!isOwner[owner]) revert InvalidOwner(owner);
        isOwner[owner] = false;
        uint256 last = _owners.length - 1;
        for (uint256 i; i <= last; ++i) {
            if (_owners[i] == owner) {
                _owners[i] = _owners[last];
                _owners.pop();
                break;
            }
        }
        emit OwnerRemoved(owner);
        _setThreshold(newThreshold);
    }

    function changeThreshold(uint256 newThreshold) external onlySelf {
        _setThreshold(newThreshold);
    }

    function _addOwner(address owner) internal {
        if (owner == address(0) || owner == address(this) || isOwner[owner]) revert InvalidOwner(owner);
        isOwner[owner] = true;
        _owners.push(owner);
        emit OwnerAdded(owner);
    }

    function _setThreshold(uint256 newThreshold) internal {
        if (newThreshold == 0 || newThreshold > _owners.length) revert InvalidThreshold();
        threshold = newThreshold;
        emit ThresholdChanged(newThreshold);
    }
}
