// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract WDPC is ERC20, ReentrancyGuard {
    constructor() ERC20("Wrapped DPC", "WDPC") {}

    function deposit() external payable nonReentrant {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external nonReentrant {
        _burn(msg.sender, amount);

        (bool success, ) = payable(msg.sender).call{value: amount}("");
        require(success, "WDPC: native transfer failed");
    }

    receive() external payable {
        _mint(msg.sender, msg.value);
    }
}
